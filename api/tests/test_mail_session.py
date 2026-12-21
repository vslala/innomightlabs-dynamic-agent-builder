"""MailSession against a fake IMAP server: folders, search, paging, reading, and what it refuses."""

from __future__ import annotations

import pytest

from src.connectors.mail import refs
from src.connectors.mail.models import MailAccount, MailCredentials
from src.connectors.mail.providers import provider_for
from src.connectors.mail.providers.base import MailSearch
from src.connectors.mail.refs import MessageRef
from src.connectors.mail.session import MailAuthError, MailError, MailSession
from src.config import settings
from src.crypto import encrypt
from tests.mail_fakes import FakeFolder, FakeImap, gmail_inbox, make_message


def account(password: str = "good-app-password") -> MailAccount:
    return MailAccount(
        account_id="acct", mail_account_id="mail1", provider="gmail", auth_method="app_password",
        address="me@gmail.com", connected_by="user1",
        encrypted_credentials=encrypt(MailCredentials(username="me@gmail.com", secret=password).model_dump_json()),
    )


def session_for(imap: FakeImap) -> MailSession:
    return MailSession.open(account(), connect=lambda endpoint: imap)  # type: ignore[arg-type,return-value]


def test_a_wrong_password_is_an_auth_error_in_fixed_words_and_the_connection_is_closed():
    imap = gmail_inbox()
    with pytest.raises(MailAuthError) as error:
        MailSession.open(account("wrong"), connect=lambda endpoint: imap)  # type: ignore[arg-type,return-value]
    assert "AUTHENTICATIONFAILED" not in str(error.value) and "Invalid credentials" not in str(error.value)
    assert imap.logged_out


def test_leaving_the_session_logs_out():
    imap = gmail_inbox()
    with session_for(imap):
        pass
    assert imap.logged_out


def test_folders_get_their_roles_from_special_use_flags():
    with session_for(gmail_inbox()) as session:
        folders = {folder.name: folder for folder in session.list_folders()}
    assert folders["INBOX"].role == "inbox"
    assert folders["[Gmail]/Sent Mail"].role == "sent"
    assert folders["[Gmail]/Drafts"].role == "drafts"
    assert folders["[Gmail]/Trash"].role == "trash"
    assert folders["[Gmail]/All Mail"].role == "all"
    assert folders["[Gmail]/Spam"].role == "spam"
    assert folders["[Gmail]"].selectable is False


def test_a_localised_folder_name_is_found_by_its_flag_and_by_its_decoded_name():
    imap = FakeImap({"Entwürfe": FakeFolder()}, list_lines=[b'(\\HasNoChildren \\Drafts) "/" "Entw&APw-rfe"'])
    with session_for(imap) as session:
        assert session.resolve_folder("drafts").name == "Entwürfe"
        assert session.resolve_folder("entwürfe").name == "Entwürfe"


def test_a_folder_name_that_arrives_as_a_literal_is_read():
    imap = FakeImap(list_lines=[(b'(\\HasNoChildren) "/" {5}', b"Notes")])  # type: ignore[list-item]
    with session_for(imap) as session:
        assert [folder.name for folder in session.list_folders()] == ["Notes"]


def test_a_special_folder_the_server_did_not_flag_is_found_by_the_providers_usual_name():
    imap = FakeImap(list_lines=[b'() "/" "INBOX"', b'() "/" "[Gmail]/Trash"'])
    with session_for(imap) as session:
        assert session.resolve_folder("trash").name == "[Gmail]/Trash"


def test_an_unknown_folder_says_which_one_and_how_to_find_the_right_one():
    with session_for(gmail_inbox()) as session:
        with pytest.raises(MailError, match="no folder called 'Nope'.*list_folders"):
            session.resolve_folder("Nope")


def test_the_inbox_is_the_default_folder():
    with session_for(gmail_inbox()) as session:
        assert session.resolve_folder("").name == "INBOX"


@pytest.mark.parametrize("after_literal", [True, False])
def test_search_lists_newest_first_with_headers_and_read_state(after_literal: bool):
    imap = gmail_inbox(
        make_message("First", "A <a@example.com>"), make_message("Second", "B <b@example.com>"), seen={1},
    )
    imap.attributes_after_literal = after_literal
    with session_for(imap) as session:
        page = session.search(session.resolve_folder("inbox"), MailSearch(), page_size=10, before=None)
    assert [message.subject for message in page.messages] == ["Second", "First"]
    assert [message.unread for message in page.messages] == [True, False]
    assert page.messages[0].from_ == "B <b@example.com>"
    assert page.messages[0].ref.uid == 2 and page.messages[0].ref.folder == "INBOX"
    assert page.next_before is None and page.total_matches == 2


def test_search_opens_the_folder_read_only_so_it_never_marks_mail_read():
    imap = gmail_inbox(make_message())
    with session_for(imap) as session:
        session.search(session.resolve_folder("inbox"), MailSearch(), page_size=10, before=None)
    assert ("select", "INBOX", True) in imap.calls
    assert not any(call[0] == "select" and call[2] is False for call in imap.calls)


def test_search_fetches_headers_without_touching_the_seen_flag():
    imap = gmail_inbox(make_message())
    with session_for(imap) as session:
        session.search(session.resolve_folder("inbox"), MailSearch(), page_size=10, before=None)
    fetches = [call for call in imap.calls if call[:2] == ("uid", "FETCH")]
    assert fetches and all("BODY.PEEK" in call[2][1] for call in fetches)


def test_the_query_goes_to_the_server_in_the_providers_dialect():
    imap = gmail_inbox(make_message())
    with session_for(imap) as session:
        session.search(session.resolve_folder("inbox"), MailSearch(text="invoice", unread=True), page_size=10, before=None)
    command = next(call for call in imap.calls if call[:2] == ("uid", "SEARCH"))
    assert command[2] == ("X-GM-RAW", '"invoice is:unread"') and command[3] is None


def test_a_non_ascii_query_is_sent_as_a_literal_and_the_literal_is_cleared_after_use():
    imap = gmail_inbox(make_message())
    with session_for(imap) as session:
        session.search(session.resolve_folder("inbox"), MailSearch(text="Müller"), page_size=10, before=None)
    command = next(call for call in imap.calls if call[:2] == ("uid", "SEARCH"))
    assert command[3] == "Müller".encode() and imap.literal is None


def test_paging_continues_below_the_last_message_returned():
    imap = gmail_inbox(*[make_message(f"Mail {n}") for n in range(1, 6)])
    with session_for(imap) as session:
        inbox = session.resolve_folder("inbox")
        first = session.search(inbox, MailSearch(), page_size=2, before=None)
        assert [message.subject for message in first.messages] == ["Mail 5", "Mail 4"]
        assert first.next_before == MessageRef("INBOX", 1000, 4) and first.total_matches == 5
        second = session.search(inbox, MailSearch(), page_size=2, before=first.next_before)
        assert [message.subject for message in second.messages] == ["Mail 3", "Mail 2"]
        last = session.search(inbox, MailSearch(), page_size=2, before=second.next_before)
        assert [message.subject for message in last.messages] == ["Mail 1"] and last.next_before is None


def test_a_page_token_from_another_folder_or_an_older_uidvalidity_is_out_of_date():
    imap = gmail_inbox(make_message())
    with session_for(imap) as session:
        inbox = session.resolve_folder("inbox")
        for stale in (MessageRef("[Gmail]/Sent Mail", 1000, 1), MessageRef("INBOX", 999, 1)):
            with pytest.raises(MailError, match="out of date"):
                session.search(inbox, MailSearch(), page_size=5, before=stale)


def test_an_empty_folder_gives_an_empty_page():
    with session_for(gmail_inbox()) as session:
        page = session.search(session.resolve_folder("inbox"), MailSearch(), page_size=5, before=None)
    assert page.messages == [] and page.next_before is None


def test_read_returns_the_plain_text_headers_and_leaves_the_message_unread():
    imap = gmail_inbox(make_message("Invoice", body="Please pay 10 EUR."))
    with session_for(imap) as session:
        message = session.read(MessageRef("INBOX", 1000, 1))
    assert message.summary.subject == "Invoice" and message.summary.unread is True
    assert message.body.strip() == "Please pay 10 EUR."
    assert not message.truncated and message.attachments == []
    fetches = [call for call in imap.calls if call[:2] == ("uid", "FETCH")]
    assert all("BODY.PEEK" in call[2][1] or "BODY" not in call[2][1] for call in fetches)


def test_a_message_with_only_html_is_read_as_markdown():
    imap = gmail_inbox(make_message(body=None, html="<p>Hello <b>world</b></p>"))
    with session_for(imap) as session:
        message = session.read(MessageRef("INBOX", 1000, 1))
    assert "Hello" in message.body and "world" in message.body and "<p>" not in message.body


def test_the_plain_text_part_is_preferred_to_the_html_one():
    imap = gmail_inbox(make_message(body="Plain wins", html="<p>HTML loses</p>"))
    with session_for(imap) as session:
        assert session.read(MessageRef("INBOX", 1000, 1)).body.strip() == "Plain wins"


def test_attachments_are_listed_by_name_type_and_size_but_not_downloaded():
    imap = gmail_inbox(make_message(attachments=(("invoice.pdf", "application/pdf", b"%PDF-1.4 ..."),)))
    with session_for(imap) as session:
        message = session.read(MessageRef("INBOX", 1000, 1))
    assert [(a.filename, a.content_type, a.size) for a in message.attachments] == [("invoice.pdf", "application/pdf", 12)]


def test_a_large_message_is_fetched_in_part_and_reported_as_cut_short(monkeypatch):
    monkeypatch.setattr(settings, "mail_max_fetch_bytes", 400)
    imap = gmail_inbox(make_message(body="word " * 500))
    with session_for(imap) as session:
        message = session.read(MessageRef("INBOX", 1000, 1))
    assert message.truncated
    fetch = [call for call in imap.calls if call[:2] == ("uid", "FETCH") and "BODY.PEEK[]" in call[2][1]][0]
    assert fetch[2][1] == "(BODY.PEEK[]<0.400>)"


def test_a_changed_uidvalidity_means_the_id_names_some_other_message():
    imap = gmail_inbox(make_message())
    imap.folders["INBOX"].uidvalidity = 2000
    with session_for(imap) as session:
        with pytest.raises(MailError, match="out of date"):
            session.read(MessageRef("INBOX", 1000, 1))


def test_a_message_that_has_gone_says_so():
    with session_for(gmail_inbox(make_message())) as session:
        with pytest.raises(MailError, match="no longer exists"):
            session.read(MessageRef("INBOX", 1000, 99))


def test_an_id_naming_a_folder_that_is_gone_is_out_of_date():
    with session_for(gmail_inbox(make_message())) as session:
        with pytest.raises(MailError, match="out of date"):
            session.read(MessageRef("Deleted folder", 1000, 1))


def test_a_message_id_built_from_a_search_reads_back_the_same_message():
    imap = gmail_inbox(make_message("Find me"))
    with session_for(imap) as session:
        page = session.search(session.resolve_folder("inbox"), MailSearch(), page_size=5, before=None)
        message = session.read(refs.decode(refs.encode(page.messages[0].ref)))
    assert message.summary.subject == "Find me"


def test_gmail_is_the_provider_the_session_uses():
    assert provider_for("gmail").imap.host == "imap.gmail.com"
