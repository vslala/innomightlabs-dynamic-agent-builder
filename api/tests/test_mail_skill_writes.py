"""The `mail` skill's changes to a mailbox: organising, drafting and sending."""

from __future__ import annotations

import smtplib

import pytest

from src.connectors.mail import refs
from src.connectors.mail.models import MailAccount, MailAccountStatus
from src.connectors.mail.refs import MessageRef
from src.connectors.mail.repository import MailAccountRepository
from src.connectors.mail.transport import MailTransportError, open_smtp
from src.connectors.mail.providers.base import ServerEndpoint
from src.skills.mail import actions
from tests.mail_fakes import FakeFolder, FakeImap, FakeSmtp, gmail_inbox, make_message
from tests.mock_data import TEST_USER_EMAIL, account_for, user_id_for
from tests.test_mail_skill_actions import config, context, save_mailbox

INBOX, DRAFTS, TRASH, ALL = "INBOX", "[Gmail]/Drafts", "[Gmail]/Trash", "[Gmail]/All Mail"
EMAIL = {"to": ["ada@example.com"], "bcc": ["boss@example.com"], "subject": "Lunch", "body": "Noon?"}


def id_of(folder: str, uid: int = 1) -> str:
    return refs.encode(MessageRef(folder, 1000, uid))


@pytest.fixture
def mailbox(dynamodb_table) -> MailAccount:
    return save_mailbox(account_for(), user_id_for(TEST_USER_EMAIL))


@pytest.fixture
def imap(monkeypatch) -> FakeImap:
    fake = gmail_inbox(make_message("One"), make_message("Two"))
    fake.folders[DRAFTS] = FakeFolder()
    fake.folders[TRASH] = FakeFolder()
    monkeypatch.setattr("src.connectors.mail.session.open_imap", lambda endpoint: fake)
    return fake


@pytest.fixture
def smtp(monkeypatch) -> FakeSmtp:
    fake = FakeSmtp()
    monkeypatch.setattr("src.connectors.mail.sender.open_smtp", lambda endpoint: fake)
    return fake


def draft_id(result: str) -> str:
    return result.split("draft_id=")[1]


async def test_marking_read_and_unread_opens_the_folder_for_writing(mailbox, imap):
    await actions.mark_read({"message_id": id_of(INBOX)}, config(mailbox), context())
    assert imap.folders[INBOX].flags[1] == "\\Seen"
    assert ("select", INBOX, False) in imap.calls
    await actions.mark_unread({"message_id": id_of(INBOX)}, config(mailbox), context())
    assert imap.folders[INBOX].flags[1] == ""


async def test_archiving_a_gmail_message_leaves_the_inbox_for_all_mail(mailbox, imap):
    assert await actions.archive({"message_id": id_of(INBOX)}, config(mailbox), context()) == "Archived."
    assert list(imap.folders[INBOX].messages) == [2] and len(imap.folders[ALL].messages) == 1
    with pytest.raises(RuntimeError, match="Only a message in the inbox"):
        await actions.archive({"message_id": id_of(ALL)}, config(mailbox), context())


async def test_deleting_moves_to_the_trash_and_never_further(mailbox, imap):
    result = await actions.batch_delete(
        {"message_ids": [id_of(INBOX, 1), id_of(INBOX, 2), id_of(INBOX, 9)]}, config(mailbox), context()
    )
    assert result.startswith("Moved 2 of 3 messages") and "no longer exists" in result
    assert not imap.folders[INBOX].messages and len(imap.folders[TRASH].messages) == 2
    with pytest.raises(RuntimeError, match="already in the trash"):
        await actions.delete({"message_id": id_of(TRASH)}, config(mailbox), context())


async def test_without_move_only_the_one_message_is_expunged(mailbox, imap):
    imap.capabilities_line = "IMAP4REV1 UIDPLUS"
    await actions.delete({"message_id": id_of(INBOX)}, config(mailbox), context())
    assert ("uid", "EXPUNGE", ("1",), None) in imap.calls and list(imap.folders[INBOX].messages) == [2]


async def test_without_move_or_uidplus_nothing_is_removed(mailbox, imap):
    imap.capabilities_line = "IMAP4REV1"
    with pytest.raises(RuntimeError, match="can't move a single message safely"):
        await actions.delete({"message_id": id_of(INBOX)}, config(mailbox), context())
    assert list(imap.folders[INBOX].messages) == [1, 2]


async def test_a_draft_is_saved_replaced_and_keeps_its_bcc(mailbox, imap, smtp):
    first = draft_id(await actions.create_draft(EMAIL, config(mailbox), context()))
    assert b"Bcc: boss@example.com" in imap.folders[DRAFTS].messages[1]

    second = draft_id(await actions.update_draft({**EMAIL, "draft_id": first, "subject": "Dinner"}, config(mailbox), context()))

    assert second != first and b"Subject: Dinner" in imap.folders[DRAFTS].messages[2]
    assert list(imap.folders[DRAFTS].messages) == [2] and not smtp.sent


async def test_sending_goes_from_the_mailbox_to_every_recipient(mailbox, imap, smtp):
    assert await actions.send(EMAIL, config(mailbox), context()) == "Sent."
    [(message, sender, recipients)] = smtp.sent
    assert sender == "me@gmail.com" and recipients == ["ada@example.com", "boss@example.com"]
    assert message["From"] == "me@gmail.com" and smtp.quit_called
    assert not [call for call in imap.calls if call[0] == "append"], "Gmail files the sent copy itself"


async def test_sending_a_draft_shows_it_first_then_removes_it(mailbox, imap, smtp):
    saved = draft_id(await actions.create_draft(EMAIL, config(mailbox), context()))

    preview = await actions.send_draft_preview({"draft_id": saved}, config(mailbox), context())
    block = preview["blocks"][0]
    assert block["to"] == ["ada@example.com"] and block["bcc"] == ["boss@example.com"]
    assert block["subject"] == "Lunch" and block["body"].strip() == "Noon?" and not smtp.sent

    assert await actions.send_draft({"draft_id": saved}, config(mailbox), context()) == "Sent."
    assert smtp.sent[0][2] == ["ada@example.com", "boss@example.com"]
    assert not imap.folders[DRAFTS].messages and len(imap.folders[TRASH].messages) == 1


async def test_only_a_draft_can_be_sent_or_replaced(mailbox, imap, smtp):
    for call in (actions.send_draft, actions.send_draft_preview):
        with pytest.raises(RuntimeError, match="isn't a draft"):
            await call({"draft_id": id_of(INBOX)}, config(mailbox), context())
    with pytest.raises(RuntimeError, match="isn't a draft"):
        await actions.update_draft({**EMAIL, "draft_id": id_of(INBOX)}, config(mailbox), context())
    assert not smtp.sent and len(imap.folders[INBOX].messages) == 2 and not imap.folders[DRAFTS].messages


async def test_an_unreachable_server_says_nothing_was_sent(mailbox, imap, monkeypatch):
    def blocked(endpoint):
        raise MailTransportError("Couldn't reach the mail server.")

    monkeypatch.setattr("src.connectors.mail.sender.open_smtp", blocked)
    with pytest.raises(RuntimeError, match="nothing was sent.*create_draft"):
        await actions.send(EMAIL, config(mailbox), context())


async def test_a_failure_while_sending_says_the_outcome_is_unknown(mailbox, imap, smtp):
    smtp.send_error = smtplib.SMTPServerDisconnected("gone")
    with pytest.raises(RuntimeError, match="may or may not have gone"):
        await actions.send(EMAIL, config(mailbox), context())


async def test_a_rejected_password_when_sending_flags_the_mailbox(mailbox, imap, smtp):
    smtp.password = "changed-since"
    with pytest.raises(RuntimeError, match="password was rejected"):
        await actions.send(EMAIL, config(mailbox), context())
    stored = MailAccountRepository().get(mailbox.account_id, mailbox.mail_account_id)
    assert stored.status is MailAccountStatus.NEEDS_RECONNECT


async def test_a_bad_recipient_is_refused_without_echoing_it(mailbox, imap, smtp):
    with pytest.raises(ValueError) as error:
        await actions.send({**EMAIL, "to": ["secret-person"]}, config(mailbox), context())
    assert "secret-person" not in str(error.value) and not smtp.sent


def test_smtp_needs_implicit_tls_on_port_465():
    with pytest.raises(MailTransportError, match="465"):
        open_smtp(ServerEndpoint("smtp.example.com", 25, "starttls"))
