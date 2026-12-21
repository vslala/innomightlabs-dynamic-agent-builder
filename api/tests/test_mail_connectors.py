"""Connecting a mailbox over IMAP: the checks, what is stored, who may see and use it."""

from __future__ import annotations

import json

import pytest

from src.config import settings
from src.connectors.mail.models import Visibility
from src.connectors.mail.repository import MailAccountRepository
from src.connectors.mail.transport import MailTransportError
from src.rate_limits.limiter import RateLimitPolicy
from tests.mail_fakes import MEMBER_EMAIL, as_, gmail_inbox
from tests.mock_data import TEST_USER_EMAIL, account_for

PASSWORD = "good-app-password"
FORM = {"address": "Me@Gmail.com", "password": PASSWORD, "display_name": "Work"}


@pytest.fixture
def imap(monkeypatch):
    """Every connection goes to one fake Gmail mailbox whose app password is PASSWORD."""
    fake = gmail_inbox()
    monkeypatch.setattr("src.connectors.mail.session.open_imap", lambda endpoint: fake)
    return fake


def connect(test_client, values: dict | None = None, *, email: str = TEST_USER_EMAIL, account: str | None = None,
            visibility: str = "personal"):
    return test_client.post(
        "/connectors/mail/accounts",
        json={"provider": "gmail", "values": values or FORM, "visibility": visibility},
        headers=as_(email, account),
    )


def mailboxes(test_client, email: str = TEST_USER_EMAIL, account: str | None = None) -> list[dict]:
    response = test_client.get("/connectors/mail/accounts", headers=as_(email, account))
    assert response.status_code == 200, response.text
    return response.json()


def test_gmail_is_offered_with_where_to_make_an_app_password(test_client):
    response = test_client.get("/connectors/mail/providers", headers=as_())
    assert [(p["key"], p["app_password_url"]) for p in response.json()] == [
        ("gmail", "https://myaccount.google.com/apppasswords")
    ]


def test_the_connect_form_asks_for_the_address_and_a_secret_password(test_client):
    form = test_client.get("/connectors/mail/providers/gmail/form", headers=as_()).json()
    fields = {field["name"]: field for field in form["form_inputs"]}
    assert list(fields) == ["address", "password", "display_name"]
    assert fields["password"]["input_type"] == "password" and fields["password"]["attr"]["secret"] == "true"
    assert fields["display_name"]["attr"]["optional"] == "true"


def test_an_unknown_provider_has_no_form(test_client):
    assert test_client.get("/connectors/mail/providers/nope/form", headers=as_()).status_code == 404


def test_connecting_stores_the_mailbox_with_its_password_encrypted_and_never_returns_it(test_client, imap):
    response = connect(test_client)

    assert response.status_code == 201, response.text
    body = response.json()
    assert body["address"] == "me@gmail.com" and body["display_name"] == "Work" and body["visibility"] == "personal"
    assert body["connected_by_me"] is True and body["status"] == "active"
    assert PASSWORD not in response.text and "credentials" not in response.text
    stored = MailAccountRepository().list_all(account_for())[0]
    assert PASSWORD not in stored.encrypted_credentials
    assert stored.credentials().username == "me@gmail.com" and stored.credentials().secret == PASSWORD
    assert imap.logged_out, "the check connection is closed"


def test_the_spaces_google_shows_in_an_app_password_are_not_part_of_it(test_client, imap):
    imap.password = "abcdefghijklmnop"
    response = connect(test_client, {**FORM, "password": "abcd efgh ijkl mnop"})
    assert response.status_code == 201, response.text


def test_a_wrong_password_is_refused_in_fixed_words_and_nothing_is_stored(test_client, imap):
    response = connect(test_client, {**FORM, "password": "not-the-password"})

    assert response.status_code == 400
    detail = response.json()["detail"]
    assert "didn't accept the address or app password" in detail
    assert "not-the-password" not in detail and "me@gmail.com" not in detail and "Invalid credentials" not in detail
    assert MailAccountRepository().list_all(account_for()) == []


@pytest.mark.parametrize("address", ["", "nope", "a@b", "a b@gmail.com", "Ada <a@gmail.com>", "ü@gmail.com", "a@gmail.com\nBcc: x@y.com"])
def test_an_address_that_is_not_one_is_refused_before_any_connection(test_client, monkeypatch, address: str):
    def never(endpoint):
        raise AssertionError("must not connect")

    monkeypatch.setattr("src.connectors.mail.session.open_imap", never)
    response = connect(test_client, {**FORM, "address": address})
    assert response.status_code == 400 and "email address" in response.json()["detail"]


def test_a_missing_password_is_refused(test_client, imap):
    assert connect(test_client, {**FORM, "password": "  "}).status_code == 400


def test_a_server_the_transport_refuses_is_reported_in_its_fixed_words(test_client, monkeypatch):
    def refused(endpoint):
        raise MailTransportError("That mail server address isn't allowed.")

    monkeypatch.setattr("src.connectors.mail.session.open_imap", refused)
    response = connect(test_client)
    assert response.status_code == 400 and response.json()["detail"] == "That mail server address isn't allowed."


def test_an_unexpected_failure_never_leaks_its_text(test_client, monkeypatch):
    def broken(endpoint):
        raise RuntimeError("secret detail me@gmail.com")

    monkeypatch.setattr("src.connectors.mail.session.open_imap", broken)
    response = connect(test_client)
    assert response.status_code == 400 and "secret" not in response.text and "me@gmail.com" not in response.text


def test_an_unknown_provider_cannot_be_connected(test_client, imap):
    response = test_client.post("/connectors/mail/accounts", json={"provider": "nope", "values": FORM}, headers=as_())
    assert response.status_code == 400


def test_a_disabled_provider_is_not_offered_or_connectable(test_client, imap, monkeypatch):
    monkeypatch.setattr(settings, "mail_providers_disabled", "gmail, other")
    assert test_client.get("/connectors/mail/providers", headers=as_()).json() == []
    assert connect(test_client).status_code == 400


def test_testing_signs_in_and_stores_nothing(test_client, imap):
    ok = test_client.post("/connectors/mail/test", json={"provider": "gmail", "values": FORM}, headers=as_())
    bad = test_client.post("/connectors/mail/test", json={"provider": "gmail", "values": {**FORM, "password": "x"}},
                           headers=as_())
    assert ok.status_code == 204 and bad.status_code == 400
    assert MailAccountRepository().list_all(account_for()) == []


def test_connecting_the_same_mailbox_again_updates_it_and_keeps_its_name_and_sharing(test_client, imap):
    first = connect(test_client).json()
    second = connect(test_client, {**FORM, "display_name": ""}).json()

    assert second["mail_account_id"] == first["mail_account_id"] and second["created_at"] == first["created_at"]
    assert second["display_name"] == "Work"
    assert len(mailboxes(test_client)) == 1


def test_a_reconnect_clears_the_needs_reconnect_state(test_client, imap):
    created = connect(test_client).json()
    stored = MailAccountRepository().list_all(account_for())[0]
    MailAccountRepository().mark_needs_reconnect(stored, "The mailbox password was rejected.")
    assert mailboxes(test_client)[0]["status"] == "needs_reconnect"

    connect(test_client)
    assert mailboxes(test_client)[0]["status"] == "active" and mailboxes(test_client)[0]["last_error"] is None
    assert created["mail_account_id"] == mailboxes(test_client)[0]["mail_account_id"]


def test_connect_attempts_are_rate_limited_per_account(test_client, imap, monkeypatch):
    monkeypatch.setattr(
        "src.connectors.mail.router.CONNECT_RATE_LIMIT", RateLimitPolicy.sliding_window("MAIL_CONNECT_TEST", limit=2, seconds=3600)
    )
    statuses = [connect(test_client, {**FORM, "password": "wrong"}).status_code for _ in range(3)]
    assert statuses == [400, 400, 429]
    blocked = connect(test_client)
    assert blocked.status_code == 429 and int(blocked.headers["Retry-After"]) > 0


def test_disconnecting_removes_the_mailbox_and_its_password(test_client, imap):
    mail_account_id = connect(test_client).json()["mail_account_id"]
    assert test_client.delete(f"/connectors/mail/accounts/{mail_account_id}", headers=as_()).status_code == 204
    assert mailboxes(test_client) == [] and MailAccountRepository().list_all(account_for()) == []


def test_disconnecting_a_mailbox_that_is_not_there_is_a_404(test_client):
    assert test_client.delete("/connectors/mail/accounts/nope", headers=as_()).status_code == 404


def test_the_display_name_can_be_changed(test_client, imap):
    mail_account_id = connect(test_client).json()["mail_account_id"]
    response = test_client.patch(f"/connectors/mail/accounts/{mail_account_id}", json={"display_name": "Home"}, headers=as_())
    assert response.status_code == 200 and response.json()["display_name"] == "Home"


# -- personal and shared -------------------------------------------------------------------------------------------


def test_any_member_may_connect_a_personal_mailbox_but_only_an_admin_may_share_one(test_client, imap, team_account):
    assert connect(test_client, email=MEMBER_EMAIL, account=team_account).status_code == 201
    shared_by_member = connect(test_client, {**FORM, "address": "team@gmail.com"}, email=MEMBER_EMAIL, account=team_account,
                               visibility="shared")
    assert shared_by_member.status_code == 403
    assert connect(test_client, {**FORM, "address": "team@gmail.com"}, account=team_account, visibility="shared").status_code == 201


def test_a_member_sees_their_own_mailboxes_and_the_shared_ones_but_not_a_colleagues_personal_one(test_client, imap, team_account):
    connect(test_client, {**FORM, "address": "admin@gmail.com"}, account=team_account)
    connect(test_client, {**FORM, "address": "team@gmail.com"}, account=team_account, visibility="shared")
    connect(test_client, {**FORM, "address": "member@gmail.com"}, email=MEMBER_EMAIL, account=team_account)

    assert {box["address"] for box in mailboxes(test_client, MEMBER_EMAIL, team_account)} == {"team@gmail.com", "member@gmail.com"}
    assert {box["address"] for box in mailboxes(test_client, account=team_account)} == {
        "admin@gmail.com", "team@gmail.com", "member@gmail.com"
    }, "an admin sees every mailbox, to be able to remove it"


def test_the_same_mailbox_connected_by_two_members_is_two_mailboxes_so_neither_takes_the_other_over(test_client, imap, team_account):
    admin = connect(test_client, account=team_account).json()
    member = connect(test_client, email=MEMBER_EMAIL, account=team_account).json()
    assert admin["mail_account_id"] != member["mail_account_id"]
    assert len(MailAccountRepository().list_all(team_account)) == 2


def test_a_member_cannot_see_change_or_remove_a_colleagues_personal_mailbox(test_client, imap, team_account):
    admin_box = connect(test_client, account=team_account).json()["mail_account_id"]
    path = f"/connectors/mail/accounts/{admin_box}"

    assert test_client.delete(path, headers=as_(MEMBER_EMAIL, team_account)).status_code == 404
    assert test_client.patch(path, json={"display_name": "mine"}, headers=as_(MEMBER_EMAIL, team_account)).status_code == 404
    assert MailAccountRepository().get(team_account, admin_box) is not None


def test_an_admin_can_remove_a_members_mailbox_but_the_member_can_remove_their_own(test_client, imap, team_account):
    first = connect(test_client, email=MEMBER_EMAIL, account=team_account).json()["mail_account_id"]
    assert test_client.delete(f"/connectors/mail/accounts/{first}", headers=as_(TEST_USER_EMAIL, team_account)).status_code == 204
    second = connect(test_client, email=MEMBER_EMAIL, account=team_account).json()["mail_account_id"]
    assert test_client.delete(f"/connectors/mail/accounts/{second}", headers=as_(MEMBER_EMAIL, team_account)).status_code == 204


def test_only_an_admin_may_change_who_can_use_a_mailbox(test_client, imap, team_account):
    box = connect(test_client, email=MEMBER_EMAIL, account=team_account).json()["mail_account_id"]
    path = f"/connectors/mail/accounts/{box}"

    assert test_client.patch(path, json={"visibility": "shared"}, headers=as_(MEMBER_EMAIL, team_account)).status_code == 403
    assert test_client.patch(path, json={"visibility": "shared"}, headers=as_(TEST_USER_EMAIL, team_account)).status_code == 200
    assert MailAccountRepository().get(team_account, box).visibility is Visibility.SHARED


def test_listing_never_carries_a_password_or_stored_secret(test_client, imap, team_account):
    connect(test_client, account=team_account)
    text = json.dumps(mailboxes(test_client, account=team_account))
    assert PASSWORD not in text and "encrypted" not in text and "secret" not in text.lower()
