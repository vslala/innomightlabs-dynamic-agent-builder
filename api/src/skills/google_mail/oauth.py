from __future__ import annotations

import secrets
from datetime import datetime, timezone
from typing import Any, Optional
from urllib.parse import urlencode

import httpx
from pydantic import BaseModel, ValidationError

from src.config import settings
from src.crypto import decrypt, encrypt
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository
from src.connectors.own_client import (
    GoogleOAuthClient,
    connected_client,
    forget_pending_client,
    pending_client,
    save_pending_client,
)
from src.skills.google_mail.models import GMAIL_MODIFY_SCOPE, GoogleMailCredentials

GOOGLE_MAIL_AUTHORIZE_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_MAIL_TOKEN_URL = "https://oauth2.googleapis.com/token"
GOOGLE_MAIL_PROVIDER_NAME = "GoogleMail"


class GoogleMailOAuthError(Exception):
    """Raised when Google Mail OAuth operations fail."""


class GoogleMailOAuthState(BaseModel):
    nonce: str
    user_email: str
    #: The account the connection is for: its credentials are the account's
    account_id: str
    agent_id: str
    skill_id: str
    return_to: str
    expires_at: int
    #: Sign in with the account's own OAuth client, and ask it for mail access
    own_client: bool = False

    def is_expired(self) -> bool:
        now_ts = int(datetime.now(timezone.utc).timestamp())
        return now_ts > self.expires_at


def _pending_client(account_id: str) -> GoogleOAuthClient:
    client = pending_client(ProviderSettingsRepository(), account_id, GOOGLE_MAIL_PROVIDER_NAME)
    if client is None:
        raise GoogleMailOAuthError("The Google client for this sign-in is missing; enter it again")
    return client


def build_authorization_url(state: str) -> str:
    if not settings.is_google_mail_oauth_configured():
        raise GoogleMailOAuthError("Google Mail OAuth is not configured")

    session = decode_state_session(state)
    own = _pending_client(session.account_id) if session and session.own_client else None
    params = {
        "client_id": own.client_id if own else settings.google_client_id,
        "redirect_uri": settings.google_mail_redirect_uri,
        "response_type": "code",
        "scope": GMAIL_MODIFY_SCOPE if own else settings.google_mail_oauth_scopes,
        "access_type": "offline",
        "prompt": "consent",
        "state": state,
    }
    return f"{GOOGLE_MAIL_AUTHORIZE_URL}?{urlencode(params)}"


def encode_state_session(session: GoogleMailOAuthState) -> str:
    return encrypt(session.model_dump_json())


def decode_state_session(state: str | None) -> Optional[GoogleMailOAuthState]:
    if not state:
        return None

    try:
        decoded = decrypt(state)
        return GoogleMailOAuthState.model_validate_json(decoded)
    except (ValidationError, Exception):
        return None


def create_state_session(
    *, user_email: str, account_id: str, agent_id: str, skill_id: str, return_to: str, ttl_seconds: int,
    client: Optional[GoogleOAuthClient] = None,
) -> GoogleMailOAuthState:
    # Reconnecting keeps the client the account is connected with
    repo = ProviderSettingsRepository()
    client = client or connected_client(repo, account_id, GOOGLE_MAIL_PROVIDER_NAME)
    if client:
        save_pending_client(repo, account_id, GOOGLE_MAIL_PROVIDER_NAME, client)
    now_ts = int(datetime.now(timezone.utc).timestamp())
    return GoogleMailOAuthState(
        nonce=secrets.token_urlsafe(32),
        user_email=user_email,
        account_id=account_id,
        agent_id=agent_id,
        skill_id=skill_id,
        return_to=return_to,
        expires_at=now_ts + ttl_seconds,
        own_client=client is not None,
    )


async def exchange_code_for_tokens(code: str, own: Optional[GoogleOAuthClient] = None) -> dict[str, Any]:
    async with httpx.AsyncClient(timeout=20.0) as client:
        response = await client.post(
            GOOGLE_MAIL_TOKEN_URL,
            data={
                "client_id": own.client_id if own else settings.google_client_id,
                "client_secret": own.client_secret if own else settings.google_client_secret,
                "code": code,
                "grant_type": "authorization_code",
                "redirect_uri": settings.google_mail_redirect_uri,
            },
            headers={"content-type": "application/x-www-form-urlencoded"},
        )

    if not response.is_success:
        raise GoogleMailOAuthError(f"Google Mail token exchange failed: {response.text}")

    payload = response.json()
    return payload if isinstance(payload, dict) else {}


def _build_credentials(tokens: dict[str, Any], own: Optional[GoogleOAuthClient]) -> GoogleMailCredentials:
    access_token = str(tokens.get("access_token") or "").strip()
    if not access_token:
        raise GoogleMailOAuthError("Google Mail token response missing access_token")

    return GoogleMailCredentials(
        access_token=access_token,
        refresh_token=tokens.get("refresh_token"),
        scope=tokens.get("scope") or (GMAIL_MODIFY_SCOPE if own else settings.google_mail_oauth_scopes),
        token_type=tokens.get("token_type") or "Bearer",
        client=own,
    ).with_token_response(tokens)


async def build_credentials_from_auth_code(code: str, session: GoogleMailOAuthState) -> GoogleMailCredentials:
    own = _pending_client(session.account_id) if session.own_client else None
    credentials = _build_credentials(await exchange_code_for_tokens(code, own), own)
    # Google lets people untick a permission; without this one the connection would do nothing they asked for
    if own and GMAIL_MODIFY_SCOPE not in credentials.scope.split():
        raise GoogleMailOAuthError("Gmail access was not granted")
    if own:
        forget_pending_client(ProviderSettingsRepository(), session.account_id, GOOGLE_MAIL_PROVIDER_NAME)
    return credentials


def save_credentials(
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
