import hashlib
import secrets
import time
from urllib.parse import urlencode
from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from pydantic import BaseModel
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any

from ..accounts import AccountService
from ..agents.access import require_own_agent
from ..iam.dependencies import get_principal
from ..iam.invitations.service import InvitationService
from ..iam.service import IamError
from ..config import settings
from ..agents.repository import AgentRepository
from ..identity import EmailTaken, Identity, IdentityRepository, normalize_email
from ..settings.models import ProviderSettings, ProviderSettingsResponse
from ..settings.access import may_manage_settings, settings_manager
from ..settings.repository import ProviderSettingsRepository
from .oauth_providers import CognitoOAuthProvider, GoogleOAuthProvider, OAuthProvider
from .openai_oauth import (
    OpenAIOAuthError,
    build_authorization_url,
    build_credentials_from_auth_code,
    decode_state_session,
    encode_state_session,
    generate_pkce_bundle,
    generate_code_challenge,
    parse_openai_callback_url,
    OpenAIOAuthState,
    save_credentials,
)
from .google_drive_oauth import (
    GoogleDriveOAuthError,
    build_authorization_url as build_google_drive_authorization_url,
    build_credentials_from_auth_code as build_google_drive_credentials_from_auth_code,
    create_state_session as create_google_drive_state_session,
    decode_state_session as decode_google_drive_state_session,
    encode_state_session as encode_google_drive_state_session,
    save_credentials as save_google_drive_credentials,
)
from src.llm.providers.openai import OPENAI
from src.skills.google_ads.oauth import (
    GoogleAdsOAuthError,
    build_authorization_url as build_google_ads_authorization_url,
    build_credentials_from_auth_code as build_google_ads_credentials_from_auth_code,
    create_state_session as create_google_ads_state_session,
    decode_state_session as decode_google_ads_state_session,
    encode_state_session as encode_google_ads_state_session,
    save_credentials as save_google_ads_credentials,
)
from src.skills.google_mail.oauth import (
    GoogleMailOAuthError,
    build_authorization_url as build_google_mail_authorization_url,
    build_credentials_from_auth_code as build_google_mail_credentials_from_auth_code,
    create_state_session as create_google_mail_state_session,
    decode_state_session as decode_google_mail_state_session,
    encode_state_session as encode_google_mail_state_session,
    save_credentials as save_google_mail_credentials,
)
from .oauth_handoff import handoff_redirect, safe_return_to
from .app_tokens import create_login_code, redeem_login_session
from .apps import (
    DEFAULT_APP,
    NONCE_COOKIE,
    is_product_app,
    login_context_from_state,
    valid_invitation_hash,
    create_state,
    forget_nonce,
    frontend_url_for,
    remember_nonce,
)
from .jwt_utils import create_access_token, get_user_for_any_app
from ..email import send_welcome_email_safe

import logging


log = logging.getLogger(__name__)
router = APIRouter(prefix="/auth", tags=["auth"])

identity_repository = IdentityRepository()
provider_settings_repository = ProviderSettingsRepository()
agent_repository = AgentRepository()
OPENAI_PKCE_TTL_SECONDS = 600
GOOGLE_DRIVE_OAUTH_TTL_SECONDS = 600
GOOGLE_MAIL_OAUTH_TTL_SECONDS = 600
GOOGLE_ADS_OAUTH_TTL_SECONDS = 600


class OpenAIStartResponse(BaseModel):
    authorize_url: str


class OpenAICompleteRequest(BaseModel):
    callback_url: str


class SkillOAuthStartRequest(BaseModel):
    agent_id: str
    skill_id: str
    return_to: str


class SkillOAuthStartResponse(BaseModel):
    authorize_url: str


@dataclass(frozen=True)
class GoogleSkillOAuthFlow:
    skill_id: str
    provider_name: str
    display_name: str
    callback_status_param: str
    ttl_seconds: int
    is_configured: Any
    create_state_session: Any
    encode_state_session: Any
    decode_state_session: Any
    build_authorization_url: Any
    build_credentials_from_auth_code: Any
    save_credentials: Any
    error_type: type[Exception]


def _google_skill_oauth_flows() -> dict[str, GoogleSkillOAuthFlow]:
    return {
        "google_drive": GoogleSkillOAuthFlow(
            skill_id="google_drive",
            provider_name="GoogleDrive",
            display_name="Google Drive",
            callback_status_param="google_drive_oauth",
            ttl_seconds=GOOGLE_DRIVE_OAUTH_TTL_SECONDS,
            is_configured=settings.is_google_drive_oauth_configured,
            create_state_session=create_google_drive_state_session,
            encode_state_session=encode_google_drive_state_session,
            decode_state_session=decode_google_drive_state_session,
            build_authorization_url=build_google_drive_authorization_url,
            build_credentials_from_auth_code=build_google_drive_credentials_from_auth_code,
            save_credentials=save_google_drive_credentials,
            error_type=GoogleDriveOAuthError,
        ),
        "google_mail": GoogleSkillOAuthFlow(
            skill_id="google_mail",
            provider_name="GoogleMail",
            display_name="Google Mail",
            callback_status_param="google_mail_oauth",
            ttl_seconds=GOOGLE_MAIL_OAUTH_TTL_SECONDS,
            is_configured=settings.is_google_mail_oauth_configured,
            create_state_session=create_google_mail_state_session,
            encode_state_session=encode_google_mail_state_session,
            decode_state_session=decode_google_mail_state_session,
            build_authorization_url=build_google_mail_authorization_url,
            build_credentials_from_auth_code=build_google_mail_credentials_from_auth_code,
            save_credentials=save_google_mail_credentials,
            error_type=GoogleMailOAuthError,
        ),
        "google_ads": GoogleSkillOAuthFlow(
            skill_id="google_ads",
            provider_name="GoogleAds",
            display_name="Google Ads",
            callback_status_param="google_ads_oauth",
            ttl_seconds=GOOGLE_ADS_OAUTH_TTL_SECONDS,
            is_configured=settings.is_google_ads_oauth_configured,
            create_state_session=create_google_ads_state_session,
            encode_state_session=encode_google_ads_state_session,
            decode_state_session=decode_google_ads_state_session,
            build_authorization_url=build_google_ads_authorization_url,
            build_credentials_from_auth_code=build_google_ads_credentials_from_auth_code,
            save_credentials=save_google_ads_credentials,
            error_type=GoogleAdsOAuthError,
        ),
    }


def _extract_openai_state_session(state: str | None) -> OpenAIOAuthState | None:
    return decode_state_session(state)


def _manual_openai_callback_page() -> HTMLResponse:
    return HTMLResponse(
        content=(
            "<!doctype html><html><head><title>OpenAI OAuth Callback</title>"
            "<meta name='viewport' content='width=device-width, initial-scale=1' /></head>"
            "<body style='font-family:Arial,sans-serif;max-width:720px;margin:40px auto;padding:0 16px;'>"
            "<h2>OpenAI Login Complete</h2>"
            "<p>Copy the full URL from your browser address bar and paste it into the OpenAI settings form in Innomightlabs.</p>"
            "<p>If you were expecting an automatic redirect, this is normal for manual OAuth mode.</p>"
            "</body></html>"
        ),
        status_code=200,
    )


def _get_provider(provider_name: str) -> OAuthProvider:
    if provider_name == "google":
        if not settings.is_google_oauth_configured():
            raise HTTPException(status_code=500, detail="Google OAuth is not configured")
        return GoogleOAuthProvider()
    if provider_name == "cognito":
        missing = []
        if not settings.cognito_domain:
            missing.append("COGNITO_DOMAIN")
        if not settings.cognito_client_id:
            missing.append("COGNITO_CLIENT_ID")
        if not settings.cognito_client_secret:
            missing.append("COGNITO_CLIENT_SECRET")
        if missing:
            raise HTTPException(status_code=500, detail=f"Cognito is not configured: {', '.join(missing)}")
        return CognitoOAuthProvider()
    raise HTTPException(status_code=404, detail="Unknown auth provider")


def _redirect_auth_error(error: str, app: str = DEFAULT_APP) -> RedirectResponse:
    return forget_nonce(RedirectResponse(url=f"{frontend_url_for(app)}/login?{urlencode({'error': error})}"))


def _start_login(
    provider_name: str,
    app: str,
    invitation: str | None = None,
    code_challenge: str | None = None,
    code_challenge_method: str = "S256",
) -> RedirectResponse:
    if code_challenge is not None and code_challenge_method != "S256":
        raise HTTPException(status_code=400, detail="Only the S256 code challenge method is supported")
    if invitation is not None:
        if app != DEFAULT_APP:
            raise HTTPException(status_code=400, detail="Invitation context is only supported by the default app")
        if not valid_invitation_hash(invitation):
            return _redirect_auth_error("invitation_invalid")
        invitation = invitation.lower()
        try:
            InvitationService().pending_by_hash(invitation)
        except IamError:
            return _redirect_auth_error("invitation_invalid")
    provider = _get_provider(provider_name)
    login = create_state(app, invitation, code_challenge)
    authorization_url, _state = provider.get_authorization_url(state=login.state)
    return remember_nonce(RedirectResponse(url=authorization_url), login.nonce)


@router.get("/google")
async def login_with_google(
    app: str = DEFAULT_APP,
    invitation: str | None = None,
    code_challenge: str | None = None,
    code_challenge_method: str = "S256",
) -> RedirectResponse:
    """Redirect user to Google OAuth consent screen. The store apps also send a PKCE challenge."""
    return _start_login("google", app, invitation, code_challenge, code_challenge_method)


@router.get("/cognito")
async def login_with_cognito(
    app: str = DEFAULT_APP,
    invitation: str | None = None,
    code_challenge: str | None = None,
    code_challenge_method: str = "S256",
) -> RedirectResponse:
    """Redirect user to Cognito Hosted UI. The store apps also send a PKCE challenge."""
    return _start_login("cognito", app, invitation, code_challenge, code_challenge_method)


class LoginCodeRequest(BaseModel):
    code: str


class LoginSessionResponse(BaseModel):
    token: str
    # True only when this login created the account; the SPA fires GA sign_up (secondary) on it.
    is_new_user: bool = False
    provider: str | None = None
    signup_event_id: str | None = None


@router.post("/session", response_model=LoginSessionResponse)
async def redeem_login_code(body: LoginCodeRequest) -> LoginSessionResponse:
    """Trade the one-time code from /login-success for a session token, so the token never sits in a URL."""
    redemption = redeem_login_session(body.code, DEFAULT_APP)
    user = identity_repository.get(redemption.user_id) if redemption else None
    if not redemption or not user or not user.is_active:
        raise HTTPException(status_code=401, detail="Invalid or expired login code")
    return LoginSessionResponse(
        token=create_access_token(user), is_new_user=redemption.is_new_user,
        provider=redemption.provider, signup_event_id=redemption.signup_event_id,
    )


def _email_verified(user_info: dict[str, Any]) -> bool:
    """Google says verified_email, Cognito says email_verified (sometimes as a string)."""
    value = user_info.get("email_verified", user_info.get("verified_email"))
    return value is True or str(value).lower() == "true"


@router.post("/openai/start", response_model=OpenAIStartResponse)
async def start_openai_oauth(request: Request):
    """
    Start backend-owned OpenAI OAuth PKCE flow.
    """
    if not settings.is_openai_oauth_configured():
        raise HTTPException(status_code=500, detail="OpenAI OAuth is not configured")

    user_email = getattr(request.state, "user_email", None)
    if not user_email:
        raise HTTPException(status_code=401, detail="Unauthorized")
    principal = settings_manager(get_principal(request))

    nonce, code_verifier = generate_pkce_bundle()
    code_challenge = generate_code_challenge(code_verifier)
    now_ts = int(datetime.now(timezone.utc).timestamp())

    session = OpenAIOAuthState(
        nonce=nonce,
        code_verifier=code_verifier,
        user_email=user_email,
        account_id=principal.account_id,
        return_to=f"{settings.frontend_url}/dashboard/settings",
        expires_at=now_ts + OPENAI_PKCE_TTL_SECONDS,
    )
    state = encode_state_session(session)
    authorize_url = build_authorization_url(state=state, code_challenge=code_challenge)
    return OpenAIStartResponse(authorize_url=authorize_url)


@router.post("/openai/complete", response_model=ProviderSettingsResponse)
async def complete_openai_oauth(
    request: Request,
    body: OpenAICompleteRequest,
) -> ProviderSettingsResponse:
    """Complete OpenAI OAuth by parsing pasted callback URL and exchanging code."""
    if not settings.is_openai_oauth_configured():
        raise HTTPException(status_code=500, detail="OpenAI OAuth is not configured")

    user_email = getattr(request.state, "user_email", None)
    if not user_email:
        raise HTTPException(status_code=401, detail="Unauthorized")

    try:
        code, state = parse_openai_callback_url(body.callback_url)
        session = _extract_openai_state_session(state)
        if not session:
            raise HTTPException(
                status_code=400,
                detail="Invalid OpenAI OAuth state. Please restart the OpenAI connect flow and try again.",
            )
        if session.is_expired():
            raise HTTPException(
                status_code=400,
                detail="OpenAI OAuth session expired. Please start the connect flow again.",
            )
        if session.user_email != user_email:
            raise HTTPException(
                status_code=400,
                detail="OpenAI OAuth callback does not match the currently signed-in user.",
            )
        if not may_manage_settings(request.state.user_id, session.account_id):
            raise HTTPException(status_code=403, detail="Only an account admin can connect OpenAI.")

        credentials = await build_credentials_from_auth_code(
            code=code,
            code_verifier=session.code_verifier,
        )
        provider_settings = ProviderSettings(
            account_id=session.account_id,
            provider_name=OPENAI.name,
            encrypted_credentials="",
            auth_type="oauth",
            updated_by=request.state.user_id,
        )
        saved = save_credentials(provider_settings, provider_settings_repository, credentials)
        return ProviderSettingsResponse(
            provider_name=OPENAI.name,
            is_configured=True,
            created_at=saved.created_at,
            updated_at=saved.updated_at,
        )
    except HTTPException:
        raise
    except OpenAIOAuthError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception as e:
        log.error("Unexpected OpenAI OAuth completion error: %s", e, exc_info=True)
        raise HTTPException(status_code=500, detail="Failed to complete OpenAI OAuth flow")


async def _start_google_skill_oauth(
    *,
    request: Request,
    body: SkillOAuthStartRequest,
    flow: GoogleSkillOAuthFlow,
) -> SkillOAuthStartResponse:
    if not flow.is_configured():
        raise HTTPException(status_code=500, detail=f"{flow.display_name} OAuth is not configured")

    user_email = getattr(request.state, "user_email", None)
    if not user_email:
        raise HTTPException(status_code=401, detail="Unauthorized")
    if body.skill_id != flow.skill_id:
        raise HTTPException(status_code=400, detail=f"Unsupported skill for {flow.display_name} OAuth")
    principal = get_principal(request)
    require_own_agent(principal, body.agent_id, "skills:Install", agent_repository)
    # The Google account becomes the account's, which every member's agents then use: an admin connects it
    settings_manager(principal)
    return _google_skill_authorize(flow, user_email=user_email, account_id=principal.account_id,
                                   agent_id=body.agent_id, return_to=body.return_to)


def _google_skill_authorize(
    flow: GoogleSkillOAuthFlow, *, user_email: str, account_id: str, agent_id: str, return_to: str
) -> SkillOAuthStartResponse:
    try:
        return_to = safe_return_to(return_to)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    session = flow.create_state_session(
        user_email=user_email,
        account_id=account_id,
        agent_id=agent_id,
        skill_id=flow.skill_id,
        return_to=return_to,
        ttl_seconds=flow.ttl_seconds,
    )
    return SkillOAuthStartResponse(authorize_url=flow.build_authorization_url(state=flow.encode_state_session(session)))


async def _google_skill_oauth_callback(
    *,
    flow: GoogleSkillOAuthFlow,
    code: str | None,
    error: str | None,
    state: str | None,
) -> RedirectResponse:
    """Hand the result to the SPA; it completes the connection as the signed-in user (see oauth_handoff)."""
    session = flow.decode_state_session(state)
    return handoff_redirect(
        _handoff_return_to(session.return_to if session else None, f"{settings.frontend_url}/dashboard/agents"),
        flow=flow.skill_id,
        state=state,
        code=code,
        error=error,
    )


def _handoff_return_to(return_to: str | None, fallback: str) -> str:
    try:
        return safe_return_to(return_to or fallback)
    except ValueError:
        return fallback


async def complete_google_skill_oauth(
    flow: GoogleSkillOAuthFlow, *, state: str | None, code: str | None, error: str | None, user_email: str,
    user_id: str,
) -> dict[str, str]:
    """Store the credentials in the account the flow was started for, if the signed-in user started it and may
    still manage that account's settings. Returns the page's result parameters."""
    session = flow.decode_state_session(state)
    status_param = flow.callback_status_param
    if not session or session.user_email != user_email:
        return {"skill_oauth": "error", status_param: "error", "reason": "invalid_state"}
    if not may_manage_settings(user_id, session.account_id):
        return {"skill_oauth": "error", status_param: "error", "reason": "not_allowed"}

    result = {"skill_oauth": "success", status_param: "success", "agent_id": session.agent_id, "skill_id": session.skill_id}
    failure = {**result, "skill_oauth": "error", status_param: "error"}
    if session.is_expired():
        return {**failure, "reason": "expired"}
    if error:
        return {**failure, "reason": "cancelled"}
    if not code:
        return {**failure, "reason": "missing_code"}

    try:
        credentials = await flow.build_credentials_from_auth_code(code)
        provider_settings = ProviderSettings(
            account_id=session.account_id,
            provider_name=flow.provider_name,
            encrypted_credentials="",
            auth_type="oauth",
            updated_by=user_id,
        )
        flow.save_credentials(provider_settings, provider_settings_repository, credentials)
        return result
    except Exception as e:
        log.error("%s OAuth completion failed: %s", flow.display_name, e, exc_info=True)
        return {**failure, "reason": "callback_failed"}


@router.post("/google-drive/start", response_model=SkillOAuthStartResponse)
async def start_google_drive_oauth(
    request: Request,
    body: SkillOAuthStartRequest,
) -> SkillOAuthStartResponse:
    return await _start_google_skill_oauth(
        request=request,
        body=body,
        flow=_google_skill_oauth_flows()["google_drive"],
    )


@router.get("/google-drive/callback")
async def google_drive_oauth_callback(
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    return await _google_skill_oauth_callback(
        flow=_google_skill_oauth_flows()["google_drive"],
        code=code,
        error=error,
        state=state,
    )


@router.post("/google-mail/start", response_model=SkillOAuthStartResponse)
async def start_google_mail_oauth(
    request: Request,
    body: SkillOAuthStartRequest,
) -> SkillOAuthStartResponse:
    return await _start_google_skill_oauth(
        request=request,
        body=body,
        flow=_google_skill_oauth_flows()["google_mail"],
    )


@router.get("/google-mail/callback")
async def google_mail_oauth_callback(
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    return await _google_skill_oauth_callback(
        flow=_google_skill_oauth_flows()["google_mail"],
        code=code,
        error=error,
        state=state,
    )


@router.post("/google-ads/start", response_model=SkillOAuthStartResponse)
async def start_google_ads_oauth(
    request: Request,
    body: SkillOAuthStartRequest,
) -> SkillOAuthStartResponse:
    return await _start_google_skill_oauth(
        request=request,
        body=body,
        flow=_google_skill_oauth_flows()["google_ads"],
    )


@router.get("/google-ads/callback")
async def google_ads_oauth_callback(
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    return await _google_skill_oauth_callback(
        flow=_google_skill_oauth_flows()["google_ads"],
        code=code,
        error=error,
        state=state,
    )


async def _oauth_callback(
    provider_name: str,
    *,
    code: str | None,
    error: str | None,
    state: str | None,
    nonce: str | None,
):
    """Handle OAuth callback from an external provider."""
    context = login_context_from_state(state, nonce)
    if context is None:
        return _redirect_auth_error("auth_failed")
    app, invitation = context.app, context.invitation
    if error:
        # Provider error text is untrusted and must not echo invitation context.
        return _redirect_auth_error("auth_failed" if invitation else error, app)

    if not code:
        raise HTTPException(status_code=400, detail="Missing authorization code")

    try:
        provider = _get_provider(provider_name)
        tokens = await provider.exchange_code_for_tokens(code)
        access_token = tokens.get("access_token")

        if not access_token:
            raise HTTPException(status_code=400, detail="Failed to get access token")

        user_info = await provider.get_user_info(access_token)

        email = user_info.get("email")
        name = user_info.get("name") or user_info.get("preferred_username")
        picture = user_info.get("picture")

        if not email:
            raise HTTPException(status_code=400, detail="Failed to get user email")
        # Accounts are matched by email, so an unverified one could claim someone else's.
        if not _email_verified(user_info):
            return _redirect_auth_error("invitation_invalid" if invitation else "email_not_verified", app)

        if invitation is not None:
            try:
                invite = InvitationService().pending_by_hash(invitation)
            except IamError:
                return _redirect_auth_error("invitation_invalid", app)
            if normalize_email(email) != normalize_email(invite.email):
                return _redirect_auth_error("invitation_email_mismatch", app)

        name = name or email.split("@")[0]
        user, is_new_user = identity_repository.find_or_create(email, name, picture=picture, email_verified=True)
        if not is_new_user:
            identity_repository.update_profile(user.user_id, name=name, picture=picture, email_verified=True)
        # The store apps are the product too: the same personal account and welcome as the web
        if is_product_app(app) and invitation is None:
            AccountService().ensure_personal_account(user)

        # The welcome email is InnomightLabs-branded, so other apps send their own
        if is_new_user and is_product_app(app):
            await send_welcome_email_safe(email)

        # Every app redeems a one-time code (our SPA at /auth/session, other apps' backends at
        # /auth/token); the token never touches the browser URL.
        login_code = create_login_code(user.user_id, app, context.code_challenge, is_new_user=is_new_user, provider=provider_name)
        query = {"code": login_code}
        if invitation is not None:
            # The browser retains the redeemable token; OAuth never accepts or grants membership.
            query["invitation"] = "1"
        return forget_nonce(
            RedirectResponse(url=f"{frontend_url_for(app)}/login-success?{urlencode(query)}")
        )

    except Exception as e:
        log.error(f"OAuth callback error ({provider_name}): {e}", exc_info=True)
        return _redirect_auth_error("auth_failed", app)


@router.get("/callback")
async def oauth_callback(
    request: Request,
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    """Handle OAuth callback from Google (legacy route) or OpenAI (state payload flow)."""
    state_session = _extract_openai_state_session(state)
    if state_session:
        return _manual_openai_callback_page()
    return await _oauth_callback(
        "google", code=code, error=error, state=state, nonce=request.cookies.get(NONCE_COOKIE)
    )


@router.get("/callback/google")
async def oauth_callback_google(
    request: Request,
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    """Handle OAuth callback from Google."""
    return await _oauth_callback(
        "google", code=code, error=error, state=state, nonce=request.cookies.get(NONCE_COOKIE)
    )


@router.get("/callback/cognito")
async def oauth_callback_cognito(
    request: Request,
    code: str = Query(None),
    error: str = Query(None),
    state: str = Query(None),
):
    """Handle OAuth callback from Cognito."""
    return await _oauth_callback(
        "cognito", code=code, error=error, state=state, nonce=request.cookies.get(NONCE_COOKIE)
    )


@router.get("/me")
async def get_current_user_info(
    user: Identity = Depends(get_user_for_any_app),
):
    """Get current authenticated user info."""
    return {
        "user_id": user.user_id,
        "email": user.email,
        "name": user.name,
        "picture": user.picture,
    }


class LocalSignupRequest(BaseModel):
    username: str
    password: str


class LocalLoginRequest(BaseModel):
    username: str
    password: str


class LocalAuthResponse(BaseModel):
    token: str
    email: str
    name: str


def _hash_password(password: str, salt: bytes | None = None) -> tuple[str, str]:
    """Hash password using PBKDF2-SHA256."""
    if salt is None:
        salt = secrets.token_bytes(32)

    hashed = hashlib.pbkdf2_hmac('sha256', password.encode('utf-8'), salt, 100000)
    return hashed.hex(), salt.hex()


def _verify_password(password: str, hashed_password: str, salt: str) -> bool:
    """Verify password against stored hash."""
    salt_bytes = bytes.fromhex(salt)
    computed_hash, _ = _hash_password(password, salt_bytes)
    return computed_hash == hashed_password


@router.post("/local/signup", response_model=LocalAuthResponse)
async def local_signup(payload: LocalSignupRequest):
    """
    Dev-only endpoint for local testing with username/password.

    Creates a user with email format: {username}@example.com
    Only available when ENVIRONMENT is 'dev' or 'local'.
    """
    if settings.environment not in ["dev", "local"]:
        raise HTTPException(
            status_code=403,
            detail="Local signup is only available in development environment"
        )

    # Create email from username using example.com (RFC 2606 reserved domain)
    email = f"{payload.username}@example.com"

    # Hash password
    hashed_password, salt = _hash_password(payload.password)

    # Calculate TTL: 7 days from now (Unix timestamp in seconds)
    ttl_timestamp = int(time.time() + (7 * 24 * 60 * 60))

    # The identity and its email index both expire with the TTL
    try:
        user = identity_repository.create(Identity(
            email=email,
            name=payload.username,
            password_hash=hashed_password,
            password_salt=salt,
            ttl=ttl_timestamp,
        ))
    except EmailTaken:
        raise HTTPException(status_code=400, detail="Username already taken")
    AccountService().ensure_personal_account(user)

    # Generate JWT token
    jwt_token = create_access_token(user)

    return LocalAuthResponse(
        token=jwt_token,
        email=user.email,
        name=user.name
    )


@router.post("/local/login", response_model=LocalAuthResponse)
async def local_login(payload: LocalLoginRequest):
    """
    Dev-only endpoint for logging in with username/password.

    Only available when ENVIRONMENT is 'dev' or 'local'.
    """
    if settings.environment not in ["dev", "local"]:
        raise HTTPException(
            status_code=403,
            detail="Local login is only available in development environment"
        )

    # Create email from username
    email = f"{payload.username}@example.com"

    # Get user from database
    user = identity_repository.find_by_email(email)
    if not user:
        raise HTTPException(
            status_code=401,
            detail="Invalid username or password"
        )

    # Check if user has password (is a local dev user)
    if not user.password_hash or not user.password_salt:
        raise HTTPException(
            status_code=401,
            detail="Invalid username or password"
        )

    # Verify password
    if not _verify_password(payload.password, user.password_hash, user.password_salt):
        raise HTTPException(
            status_code=401,
            detail="Invalid username or password"
        )

    AccountService().ensure_personal_account(user)

    # Generate JWT token
    jwt_token = create_access_token(user)

    return LocalAuthResponse(
        token=jwt_token,
        email=user.email,
        name=user.name
    )
