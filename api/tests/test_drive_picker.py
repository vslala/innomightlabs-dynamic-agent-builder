import json
from datetime import datetime, timedelta, timezone

import pytest

from src.config import settings
from src.crypto import encrypt
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository
from tests.mock_data import account_for, TEST_USER_EMAIL

PICKER = "/connectors/google_drive/picker"


@pytest.fixture(autouse=True)
def picker_configured(monkeypatch):
    monkeypatch.setattr(settings, "google_picker_api_key", "browser-key")
    monkeypatch.setattr(settings, "google_client_id", "326410163008-abc.apps.googleusercontent.com")


def connect(scope: str) -> None:
    ProviderSettingsRepository().save(ProviderSettings(
        account_id=account_for(TEST_USER_EMAIL), provider_name="GoogleDrive", auth_type="oauth",
        encrypted_credentials=encrypt(json.dumps({
            "access_token": "drive-token", "refresh_token": "refresh", "scope": scope,
            "expires_at": (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat(),
        })),
    ))


def has_picker(test_client, auth_headers) -> bool:
    listed = test_client.get("/connectors", headers=auth_headers).json()
    return next(item["has_file_picker"] for item in listed if item["connector_id"] == "google_drive")


def test_the_picker_gets_a_token_limited_to_chosen_files(test_client, auth_headers, dynamodb_table):
    connect(settings.google_drive_oauth_scopes)

    response = test_client.get(PICKER, headers=auth_headers)

    assert response.status_code == 200
    assert response.json() == {"access_token": "drive-token", "api_key": "browser-key", "app_id": "326410163008"}
    assert response.headers["cache-control"] == "no-store"
    assert has_picker(test_client, auth_headers)


def test_a_token_with_wider_access_never_reaches_the_browser(test_client, auth_headers, dynamodb_table):
    connect("https://www.googleapis.com/auth/drive")

    response = test_client.get(PICKER, headers=auth_headers)

    assert response.status_code == 409
    assert "Reconnect Google Drive" in response.json()["detail"]
    assert "drive-token" not in response.text


def test_the_picker_needs_a_connection(test_client, auth_headers, dynamodb_table):
    response = test_client.get(PICKER, headers=auth_headers)

    assert response.status_code == 409
    assert response.json()["detail"] == "Google Drive isn't connected."


def test_without_a_picker_key_there_is_no_choosing(test_client, auth_headers, dynamodb_table, monkeypatch):
    monkeypatch.setattr(settings, "google_picker_api_key", "")
    connect(settings.google_drive_oauth_scopes)

    assert test_client.get(PICKER, headers=auth_headers).status_code == 409
    assert not has_picker(test_client, auth_headers)


def test_the_picker_needs_a_signed_in_person(test_client, dynamodb_table):
    assert test_client.get(PICKER).status_code == 401
