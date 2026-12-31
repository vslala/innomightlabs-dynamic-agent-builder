"""Gmail connected through the person's own Google Cloud OAuth client, which is what reaches messages."""

from __future__ import annotations

import asyncio
import json
from datetime import datetime, timedelta, timezone
from urllib.parse import parse_qs, urlparse

import httpx
import pytest

from src.config import settings
from src.crypto import decrypt, encrypt
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository
from src.skills.google_mail import actions
from src.skills.google_mail.models import GMAIL_MODIFY_SCOPE, GoogleMailCredentials
from tests.mock_data import account_for, TEST_USER_EMAIL
from tests.oauth_handoff import handoff_result

CLIENT = {"client_id": "123456-abc.apps.googleusercontent.com", "client_secret": "own-client-secret"}
RETURN_TO = "http://localhost:5173/dashboard/connectors"
LABELS_SCOPE = "https://www.googleapis.com/auth/gmail.labels"


@pytest.fixture
def google(monkeypatch):
    """Google's token endpoint and Gmail: what was sent, and the scope the token comes back with."""
    requests: list[httpx.Request] = []
    granted = {"scope": GMAIL_MODIFY_SCOPE}

    def handler(request: httpx.Request) -> httpx.Response:
        requests.append(request)
        if request.url.host == "oauth2.googleapis.com":
            return httpx.Response(200, json={"access_token": "at", "refresh_token": "rt", "expires_in": 3600, **granted})
        return httpx.Response(200, json={"labels": [], "messages": []})

    real = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kwargs: real(**{**kwargs, "transport": httpx.MockTransport(handler)}))
    return requests, granted


def authorize(test_client, auth_headers, client: dict = CLIENT) -> dict[str, list[str]]:
    response = test_client.post(
        "/connectors/google_mail/client/start", headers=auth_headers, json={"values": client, "return_to": RETURN_TO}
    )
    assert response.status_code == 200, response.text
    return parse_qs(urlparse(response.json()["authorize_url"]).query)


def finish(test_client, state: list[str]) -> dict[str, list[str]]:
    response = test_client.get(
        "/auth/google-mail/callback", params={"code": "code", "state": state[0]}, follow_redirects=False
    )
    return handoff_result(test_client, response)


def stored(name: str = "GoogleMail"):
    return ProviderSettingsRepository().find_by_provider(account_for(TEST_USER_EMAIL), name)


def credentials() -> GoogleMailCredentials:
    return GoogleMailCredentials.model_validate_json(decrypt(stored().encrypted_credentials))


def connect(scope: str, *, own: bool, expired: bool = False) -> None:
    ProviderSettingsRepository().save(ProviderSettings(
        account_id=account_for(TEST_USER_EMAIL), provider_name="GoogleMail", auth_type="oauth",
        encrypted_credentials=encrypt(json.dumps({
            "access_token": "at", "refresh_token": "rt", "scope": scope, "client": CLIENT if own else None,
            "expires_at": (datetime.now(timezone.utc) + timedelta(hours=-1 if expired else 1)).isoformat(),
        })),
    ))


def gmail_status(test_client, auth_headers) -> dict:
    listed = test_client.get("/connectors", headers=auth_headers).json()
    return next(item for item in listed if item["connector_id"] == "google_mail")


def run(action, arguments: dict | None = None) -> str:
    context = {"account_id": account_for(TEST_USER_EMAIL), "owner_email": TEST_USER_EMAIL}
    return asyncio.run(action(arguments or {}, {}, context))


def test_the_form_says_which_redirect_uri_to_register(test_client, auth_headers):
    form = test_client.get("/connectors/google_mail/client/form", headers=auth_headers).json()

    assert [field["name"] for field in form["form_inputs"]] == ["client_id", "client_secret"]
    assert form["submit_path"] == "/connectors/google_mail/client/start"
    assert settings.google_mail_redirect_uri in form["instructions"]
    assert "apis/library/gmail.googleapis.com" in form["instructions"]


@pytest.mark.parametrize("connector_id", ["google_drive", "google_ads", "nope"])
def test_only_a_connector_that_declares_it_takes_a_client(test_client, auth_headers, connector_id):
    path = f"/connectors/{connector_id}/client"

    assert test_client.get(f"{path}/form", headers=auth_headers).status_code == 404
    assert test_client.post(
        f"{path}/start", headers=auth_headers, json={"values": CLIENT, "return_to": RETURN_TO}
    ).status_code == 404


def test_their_own_client_is_asked_for_mail_access_and_kept(test_client, auth_headers, dynamodb_table, google):
    requests, _ = google

    query = authorize(test_client, auth_headers)

    assert query["client_id"] == [CLIENT["client_id"]]
    assert query["scope"] == [GMAIL_MODIFY_SCOPE]
    assert query["redirect_uri"] == [settings.google_mail_redirect_uri]
    assert query["access_type"] == ["offline"]
    assert CLIENT["client_secret"] not in str(query)

    result = finish(test_client, query["state"])

    assert result["google_mail_oauth"] == ["success"]
    exchange = parse_qs(requests[0].content.decode())
    assert exchange["client_secret"] == [CLIENT["client_secret"]]
    assert credentials().client.client_id == CLIENT["client_id"]
    assert CLIENT["client_secret"] not in stored().encrypted_credentials
    assert stored("GoogleMailClient") is None
    status = gmail_status(test_client, auth_headers)
    assert status["connected"] and status["own_client"]["in_use"]


def test_refusing_mail_access_connects_nothing(test_client, auth_headers, dynamodb_table, google):
    _, granted = google
    granted["scope"] = LABELS_SCOPE

    result = finish(test_client, authorize(test_client, auth_headers)["state"])

    assert result["google_mail_oauth"] == ["error"]
    assert stored() is None


def test_reconnecting_keeps_their_client(test_client, auth_headers, dynamodb_table, google):
    connect(GMAIL_MODIFY_SCOPE, own=True)

    response = test_client.post("/connectors/google_mail/start", headers=auth_headers, json={"return_to": RETURN_TO})

    query = parse_qs(urlparse(response.json()["authorize_url"]).query)
    assert query["client_id"] == [CLIENT["client_id"]]
    assert finish(test_client, query["state"])["google_mail_oauth"] == ["success"]


def test_disconnecting_forgets_an_abandoned_client_too(test_client, auth_headers, dynamodb_table, google):
    connect(GMAIL_MODIFY_SCOPE, own=True)
    authorize(test_client, auth_headers)
    assert stored("GoogleMailClient") is not None

    assert test_client.delete("/connectors/google_mail", headers=auth_headers).status_code == 204

    assert stored() is None and stored("GoogleMailClient") is None


@pytest.mark.parametrize("values", [{}, {"client_id": "nope", "client_secret": "own-client-secret"},
                                    {**CLIENT, "client_secret": "has spaces in it"}])
def test_a_bad_client_is_refused_without_repeating_it(test_client, auth_headers, dynamodb_table, values):
    response = test_client.post(
        "/connectors/google_mail/client/start", headers=auth_headers, json={"values": values, "return_to": RETURN_TO}
    )

    assert response.status_code == 400
    assert "secret" in response.json()["detail"] and "own-client-secret" not in response.text


def test_connecting_needs_a_signed_in_person(test_client, dynamodb_table):
    assert test_client.get("/connectors/google_mail/client/form").status_code == 401
    assert test_client.post(
        "/connectors/google_mail/client/start", json={"values": CLIENT, "return_to": RETURN_TO}
    ).status_code == 401


def test_their_client_reads_mail_and_is_used_to_refresh(dynamodb_table, google):
    requests, _ = google
    connect(GMAIL_MODIFY_SCOPE, own=True, expired=True)

    run(actions.search)

    refresh = parse_qs(requests[0].content.decode())
    assert refresh["client_id"] == [CLIENT["client_id"]] and refresh["client_secret"] == [CLIENT["client_secret"]]
    assert requests[1].url.path == "/gmail/v1/users/me/messages"
    assert credentials().client.client_id == CLIENT["client_id"], "refreshing keeps their client"


@pytest.mark.parametrize("scope", [LABELS_SCOPE, GMAIL_MODIFY_SCOPE])
def test_our_sign_in_never_reads_mail_even_with_an_older_wider_grant(dynamodb_table, google, scope):
    requests, _ = google
    connect(scope, own=False)

    with pytest.raises(ValueError, match="only manages labels"):
        run(actions.search)

    assert requests == []
    assert run(actions.list_labels) == "No Gmail labels found."
