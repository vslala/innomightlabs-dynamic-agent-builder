"""Gmail through Google sign-in: labels only.

The platform asks for no sensitive or restricted scope, and `gmail.labels` is all that leaves for Gmail: label names and
the message counts per label, never a message. Reading, organising and sending mail is the `mail` skill's job.
"""

from __future__ import annotations

from typing import Any
from urllib.parse import quote

import httpx
from pydantic import ValidationError

from src.config import settings
from src.crypto import decrypt, encrypt
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository
from src.skills.google_mail.models import (
    GoogleMailCredentials,
    LabelRequest,
    NewLabelRequest,
    RenameLabelRequest,
)
from src.skills.runtime_context import account_of

GOOGLE_MAIL_PROVIDER_NAME = "GoogleMail"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
GMAIL_LABELS_API = "https://gmail.googleapis.com/gmail/v1/users/me/labels"


class GoogleMailError(Exception):
    pass

def _headers(access_token: str) -> dict[str, str]:
    return {
        "Authorization": f"Bearer {access_token}",
        "Accept": "application/json",
    }


def _credentials_from_provider_settings(provider_settings: ProviderSettings) -> GoogleMailCredentials:
    try:
        data = decrypt(provider_settings.encrypted_credentials)
        return GoogleMailCredentials.model_validate_json(data)
    except ValidationError as e:
        raise GoogleMailError(f"Invalid Google Mail credentials payload: {e}") from e
    except Exception as e:
        raise GoogleMailError("Invalid Google Mail credentials payload") from e


def _save_credentials(
    provider_settings: ProviderSettings,
    repo: ProviderSettingsRepository,
    credentials: GoogleMailCredentials,
) -> ProviderSettings:
    updated_settings = ProviderSettings(
        account_id=provider_settings.account_id,
        updated_by=provider_settings.updated_by,
        provider_name=provider_settings.provider_name,
        encrypted_credentials=encrypt(credentials.model_dump_json()),
        auth_type="oauth",
    )
    return repo.save(updated_settings)


async def _refresh_access_token(refresh_token: str) -> dict[str, Any]:
    async with httpx.AsyncClient(timeout=20.0) as client:
        response = await client.post(
            GOOGLE_TOKEN_URL,
            data={
                "client_id": settings.google_client_id,
                "client_secret": settings.google_client_secret,
                "refresh_token": refresh_token,
                "grant_type": "refresh_token",
            },
            headers={"content-type": "application/x-www-form-urlencoded"},
        )

    if not response.is_success:
        raise GoogleMailError(f"Google Mail token refresh failed: {response.text}")

    payload = response.json()
    return payload if isinstance(payload, dict) else {}


async def _ensure_valid_google_mail_credentials(
    provider_settings: ProviderSettings,
    repo: ProviderSettingsRepository,
    refresh_buffer_seconds: int = 60,
) -> GoogleMailCredentials:
    credentials = _credentials_from_provider_settings(provider_settings)

    if not credentials.refresh_token:
        if not credentials.access_token:
            raise GoogleMailError("Google Mail credentials are missing access_token")
        return credentials

    if not credentials.is_expiring_soon(refresh_buffer_seconds=refresh_buffer_seconds):
        return credentials

    refreshed = await _refresh_access_token(credentials.refresh_token)
    updated_credentials = credentials.with_token_response(refreshed)
    _save_credentials(provider_settings, repo, updated_credentials)
    return updated_credentials


async def _get_access_token(context: dict[str, Any]) -> str:
    repo = ProviderSettingsRepository()
    provider_settings = repo.find_by_provider(account_of(context), GOOGLE_MAIL_PROVIDER_NAME)
    if not provider_settings:
        raise ValueError("Google Mail is not connected for this account. An account admin can connect it from the Connectors page.")

    credentials = await _ensure_valid_google_mail_credentials(provider_settings, repo)
    return credentials.access_token

async def _call(
    method: str, path: str, context: dict[str, Any], *, label: str, payload: dict[str, Any] | None = None
) -> dict[str, Any]:
    access_token = await _get_access_token(context)
    async with httpx.AsyncClient(timeout=20.0) as client:
        response = await client.request(method, f"{GMAIL_LABELS_API}{path}", headers=_headers(access_token), json=payload)
    if not response.is_success:
        raise RuntimeError(f"Gmail {label} failed ({response.status_code}).")
    if not response.content:
        return {}
    result = response.json()
    return result if isinstance(result, dict) else {}


def _label_path(label_id: str) -> str:
    return f"/{quote(label_id, safe='')}"


async def list_labels(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    del arguments, config
    labels = (await _call("GET", "", context, label="label list")).get("labels") or []
    if not labels:
        return "No Gmail labels found."
    lines = ["Gmail labels:"]
    lines += [f"- id={item.get('id', '')} | name={item.get('name', '')} | type={item.get('type', '')}" for item in labels]
    return "\n".join(lines)


async def get_label(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    del config
    request = LabelRequest.model_validate(arguments)
    label = await _call("GET", _label_path(request.label_id), context, label="label lookup")
    counts = ("messagesTotal", "messagesUnread", "threadsTotal", "threadsUnread")
    return "\n".join(
        [f"Gmail label {label.get('name', request.label_id)}:", *[f"{name}={label.get(name, 0)}" for name in counts]]
    )


async def create_label(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    del config
    request = NewLabelRequest.model_validate(arguments)
    label = await _call("POST", "", context, label="create label", payload={"name": request.name})
    return f"Created Gmail label: id={label.get('id', '')} | name={label.get('name', request.name)}"


async def rename_label(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    del config
    request = RenameLabelRequest.model_validate(arguments)
    await _call("PATCH", _label_path(request.label_id), context, label="rename label", payload={"name": request.name})
    return f"Renamed the Gmail label to {request.name}."


async def delete_label(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    del config
    request = LabelRequest.model_validate(arguments)
    await _call("DELETE", _label_path(request.label_id), context, label="delete label")
    return "Deleted the Gmail label. The messages that had it are unchanged."
