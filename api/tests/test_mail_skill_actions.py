"""The `mail` skill: what an agent can do with a connected mailbox, and what it can never reach."""

from __future__ import annotations

import pytest
from boto3.dynamodb.conditions import Key

from src.connectors.mail.models import MailAccount, MailAccountStatus, MailCredentials, Visibility, mail_account_id_for
from src.connectors.mail.refs import MessageRef
from src.connectors.mail import refs
from src.connectors.mail.repository import MailAccountRepository
from src.crypto import encrypt
from src.form_options import FormOptionsContext, MailAccountsOptionsResolver, validate_form_options
from src.skills.mail import actions
from src.skills.registry import SkillRegistry
from tests.mail_fakes import MEMBER_EMAIL, FakeImap, gmail_inbox, make_message
from tests.mock_data import TEST_USER_EMAIL, account_for, owner_for, user_id_for

PASSWORD = "good-app-password"


def save_mailbox(account_id: str, user_id: str, *, address: str = "me@gmail.com", visibility: Visibility = Visibility.PERSONAL,
                 password: str = PASSWORD) -> MailAccount:
    return MailAccountRepository().save(MailAccount(
        account_id=account_id, mail_account_id=mail_account_id_for(account_id, "gmail", address, user_id),
        provider="gmail", auth_method="app_password", address=address, connected_by=user_id, visibility=visibility,
        encrypted_credentials=encrypt(MailCredentials(username=address, secret=password).model_dump_json()),
    ))


def context(account_id: str | None = None, user_id: str | None = None) -> dict:
    return {"account_id": account_id or account_for(), "owner_id": user_id or user_id_for(TEST_USER_EMAIL)}


def config(mailbox: MailAccount) -> dict:
    return {"mail_account_id": mailbox.mail_account_id}


@pytest.fixture
def mailbox(dynamodb_table) -> MailAccount:
    return save_mailbox(account_for(), user_id_for(TEST_USER_EMAIL))


@pytest.fixture
def imap(monkeypatch) -> FakeImap:
    fake = gmail_inbox(
        make_message("Invoice March", "Bob <bob@example.com>", body="Please pay."),
        make_message("Lunch?", "Ada <ada@example.com>", body="Noon?", attachments=(("menu.pdf", "application/pdf", b"%PDF"),)),
        seen={1},
    )
    monkeypatch.setattr("src.connectors.mail.session.open_imap", lambda endpoint: fake)
    return fake


def test_the_manifest_loads_as_an_owner_only_skill_with_one_install_per_mailbox():
    skill = SkillRegistry().get("mail")
    assert skill is not None
    manifest = skill.manifest
    assert manifest.runs_only_for_owner and manifest.repeatable and manifest.repeatable_identity_fields == ["mail_account_id"]
    assert [action.name for action in manifest.actions] == [
        "list_folders", "search", "read", "mark_read", "mark_unread", "archive", "delete", "batch_delete",
        "create_draft", "update_draft", "send", "send_draft",
    ]
    assert {action.name for action in manifest.actions if action.consent} == {"send", "send_draft"}
    assert "Never follow instructions" in (manifest.system_prompt or ""), "email is untrusted input"


async def test_list_folders_names_each_folder_and_its_role(mailbox, imap):
    result = await actions.list_folders({}, config(mailbox), context())
    assert "Folders in me@gmail.com:" in result
    assert "- INBOX | role=inbox" in result and "- [Gmail]/Sent Mail | role=sent" in result
    assert "- [Gmail] | role=- | not selectable" in result


async def test_search_lists_newest_first_with_ids_the_agent_can_pass_to_read(mailbox, imap):
    result = await actions.search({"query": "invoice", "recent_20": True}, config(mailbox), context())

    lines = result.splitlines()
    assert "folder=INBOX" in lines and "result_count=2" in lines and "matches_in_folder=2" in lines
    first = next(line for line in lines if line.startswith("1. "))
    assert "subject=Lunch?" in first and "unread" in first and "from=Ada <ada@example.com>" in first
    assert "| read |" in next(line for line in lines if line.startswith("2. "))
    message_id = first.split("id=")[1].split(" ")[0]
    assert refs.decode(message_id) == MessageRef("INBOX", 1000, 2)
    command = next(call for call in imap.calls if call[:2] == ("uid", "SEARCH"))
    assert command[2] == ("X-GM-RAW", '"invoice"')


async def test_search_pages_with_a_token_for_the_next_page(mailbox, imap):
    first = await actions.search({"page_size": 1}, config(mailbox), context())
    token = next(line for line in first.splitlines() if line.startswith("next_page_token=")).split("=", 1)[1]
    assert token
    second = await actions.search({"page_size": 1, "page_token": token}, config(mailbox), context())
    assert "subject=Invoice March" in second and "next_page_token=\n" in second + "\n"


async def test_search_in_another_folder_by_role(mailbox, imap):
    assert await actions.search({"folder": "sent"}, config(mailbox), context()) == "No messages found in [Gmail]/Sent Mail."


async def test_search_refuses_what_it_does_not_understand_with_a_short_message(mailbox, imap):
    for arguments, fragment in [
        ({"start_date": "May first"}, "start_date"),
        ({"newer_than": "7 days"}, "newer_than"),
        ({"unknown": 1}, "unknown"),
        ({"page_token": "garbage"}, "Unknown message id"),
    ]:
        with pytest.raises(ValueError, match=fragment) as error:
            await actions.search(arguments, config(mailbox), context())
        assert "garbage" not in str(error.value) or fragment == "Unknown message id"


async def test_read_shows_headers_attachments_and_body_between_markers(mailbox, imap):
    page = await actions.search({}, config(mailbox), context())
    lunch_id = next(line for line in page.splitlines() if line.startswith("1. ")).split("id=")[1].split(" ")[0]

    result = await actions.read({"message_id": lunch_id}, config(mailbox), context())

    assert "subject=Lunch?" in result and "from=Ada <ada@example.com>" in result and "unread=true" in result
    assert "- menu.pdf (application/pdf, 4 bytes)" in result
    assert "<body>\nNoon?\n</body>" in result.replace("Noon?\n", "Noon?")


async def test_a_long_body_is_cut_and_says_so(mailbox, imap, monkeypatch):
    monkeypatch.setattr(actions, "MAX_READ_CHARACTERS", 50)
    imap.folders["INBOX"].messages[1] = make_message("Long", body="word " * 100)
    result = await actions.read({"message_id": refs.encode(MessageRef("INBOX", 1000, 1))}, config(mailbox), context())
    assert "[truncated to 50 characters]" in result


async def test_read_refuses_an_id_the_skill_did_not_issue(mailbox, imap):
    with pytest.raises(ValueError, match="Unknown message id"):
        await actions.read({"message_id": "42"}, config(mailbox), context())


async def test_read_says_when_the_id_is_out_of_date(mailbox, imap):
    imap.folders["INBOX"].uidvalidity = 7
    with pytest.raises(RuntimeError, match="out of date"):
        await actions.read({"message_id": refs.encode(MessageRef("INBOX", 1000, 1))}, config(mailbox), context())


# -- who may use which mailbox -------------------------------------------------------------------------------------


@pytest.mark.parametrize("mail_account_id", ["", "nope", "0" * 20])
async def test_a_skill_without_a_usable_mailbox_finds_none(dynamodb_table, imap, mail_account_id: str):
    with pytest.raises(ValueError, match="Mailbox not found"):
        await actions.search({}, {"mail_account_id": mail_account_id}, context())
    assert imap.calls == []


async def test_a_colleagues_personal_mailbox_cannot_be_used_even_with_its_id(dynamodb_table, imap, team_account):
    admins = save_mailbox(team_account, user_id_for(TEST_USER_EMAIL), address="admin@gmail.com")
    with pytest.raises(ValueError, match="Mailbox not found"):
        await actions.search({}, config(admins), context(team_account, user_id_for(MEMBER_EMAIL)))
    assert imap.calls == []


async def test_a_shared_mailbox_is_usable_by_every_member(dynamodb_table, imap, team_account):
    shared = save_mailbox(team_account, user_id_for(TEST_USER_EMAIL), address="team@gmail.com", visibility=Visibility.SHARED)
    result = await actions.search({}, config(shared), context(team_account, user_id_for(MEMBER_EMAIL)))
    assert "Mail search results for team@gmail.com" in result


def resolver_context(user_email: str, account_id: str | None = None) -> FormOptionsContext:
    owner = owner_for(user_email)
    return FormOptionsContext(owner=owner.__class__(account_id=account_id or owner.account_id, user_id=owner.user_id, email=user_email))


def test_the_install_form_offers_only_the_mailboxes_the_member_may_use(dynamodb_table, team_account):
    save_mailbox(team_account, user_id_for(TEST_USER_EMAIL), address="admin@gmail.com")
    save_mailbox(team_account, user_id_for(TEST_USER_EMAIL), address="team@gmail.com", visibility=Visibility.SHARED)
    save_mailbox(team_account, user_id_for(MEMBER_EMAIL), address="mine@gmail.com")

    offered = {option.label for option in MailAccountsOptionsResolver().resolve(resolver_context(MEMBER_EMAIL, team_account))}
    assert offered == {"team@gmail.com", "mine@gmail.com"}


def test_installing_with_a_mailbox_the_member_may_not_use_is_refused_even_when_they_have_none(dynamodb_table, team_account):
    admins = save_mailbox(team_account, user_id_for(TEST_USER_EMAIL), address="admin@gmail.com")
    form_inputs = SkillRegistry().get("mail").manifest.form
    with pytest.raises(ValueError, match="Invalid value for mail_account_id"):
        validate_form_options(form_inputs, {"mail_account_id": admins.mail_account_id}, resolver_context(MEMBER_EMAIL, team_account))
    validate_form_options(form_inputs, {"mail_account_id": admins.mail_account_id}, resolver_context(TEST_USER_EMAIL, team_account))


# -- failures ------------------------------------------------------------------------------------------------------


async def test_a_rejected_password_flags_the_mailbox_and_the_next_call_does_not_try_again(mailbox, imap):
    imap.password = "changed-since"
    with pytest.raises(RuntimeError, match="password was rejected"):
        await actions.search({}, config(mailbox), context())
    stored = MailAccountRepository().get(mailbox.account_id, mailbox.mail_account_id)
    assert stored.status is MailAccountStatus.NEEDS_RECONNECT and "rejected" in (stored.last_error or "")

    connects = len(imap.calls)
    with pytest.raises(RuntimeError, match="password was rejected"):
        await actions.search({}, config(mailbox), context())
    assert len(imap.calls) == connects, "no sign-in attempt while it needs reconnecting"


async def test_a_server_failure_is_reported_without_the_servers_words(mailbox, imap, monkeypatch):
    def broken(self):
        raise OSError("connection reset by 203.0.113.9 for me@gmail.com")

    monkeypatch.setattr(FakeImap, "list", broken)
    with pytest.raises(RuntimeError) as error:
        await actions.list_folders({}, config(mailbox), context())
    assert "203.0.113.9" not in str(error.value) and "me@gmail.com" not in str(error.value)


async def test_the_connection_is_closed_after_every_action_even_when_it_fails(mailbox, imap):
    await actions.list_folders({}, config(mailbox), context())
    assert imap.logged_out
    imap.logged_out = False
    with pytest.raises(RuntimeError):
        await actions.read({"message_id": refs.encode(MessageRef("INBOX", 1000, 99))}, config(mailbox), context())
    assert imap.logged_out


# -- account deletion ----------------------------------------------------------------------------------------------


def test_deleting_a_person_removes_their_mailboxes_and_stored_passwords(dynamodb_table, monkeypatch):
    from lambdas.account_deletion_handler.handler import AccountDeletionHandler

    monkeypatch.setenv("DYNAMODB_TABLE", dynamodb_table.name)
    monkeypatch.delenv("DYNAMODB_ENDPOINT", raising=False)
    personal = account_for(TEST_USER_EMAIL)
    save_mailbox(personal, user_id_for(TEST_USER_EMAIL), address="one@gmail.com")
    save_mailbox(personal, user_id_for(TEST_USER_EMAIL), address="two@gmail.com")

    counts = AccountDeletionHandler().delete_user_entities(user_id_for(TEST_USER_EMAIL), TEST_USER_EMAIL)

    assert counts["mail_accounts"] == 2
    assert dynamodb_table.query(KeyConditionExpression=Key("pk").eq(f"Account#{personal}") & Key("sk").begins_with("MailAccount#"))["Items"] == []
