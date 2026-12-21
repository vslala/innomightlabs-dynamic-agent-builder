from __future__ import annotations

import logging
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Response, status
from fastapi.security import HTTPBearer
from pydantic import BaseModel, Field

from src.connectors.mail.connect import MailConnectError, connect_mail_account, parse_form, verify_sign_in
from src.connectors.mail.models import MailAccount, MailAccountResponse, Visibility
from src.connectors.mail.providers import enabled_providers, provider_for
from src.connectors.mail.repository import MailAccountRepository
from src.form_models import Form
from src.iam.dependencies import get_principal
from src.iam.principal import Principal
from src.rate_limits.limiter import RateLimiter, RateLimitPolicy
from src.settings.access import MANAGE_SETTINGS

log = logging.getLogger(__name__)

security = HTTPBearer()

router = APIRouter(prefix="/connectors/mail", tags=["mail-connectors"], dependencies=[Depends(security)])

Member = Annotated[Principal, Depends(get_principal)]

#: Connecting and testing both sign in to a server we're given a password for, so together they are bounded: this
#: can't be used to try passwords against someone else's mailbox.
CONNECT_RATE_LIMIT = RateLimitPolicy.sliding_window("MAIL_CONNECT", limit=10, seconds=3600)


class MailProviderResponse(BaseModel):
    key: str
    display_name: str
    description: str
    icon: str
    app_password_url: str | None = None


class MailTestRequest(BaseModel):
    provider: str
    values: dict[str, Any] = Field(default_factory=dict)


class MailConnectRequest(MailTestRequest):
    visibility: Visibility = Visibility.PERSONAL


class MailAccountPatch(BaseModel):
    display_name: str | None = Field(default=None, max_length=80)
    visibility: Visibility | None = None


def _is_admin(principal: Principal) -> bool:
    return principal.can(MANAGE_SETTINGS).allowed


def _limit(principal: Principal) -> None:
    decision = RateLimiter(CONNECT_RATE_LIMIT).acquire(principal.account_id)
    if not decision.allowed:
        raise HTTPException(
            status_code=429, detail="Too many connection attempts. Try again later.",
            headers={"Retry-After": str(decision.retry_after_seconds or 60)},
        )


@router.get("/providers", response_model=list[MailProviderResponse])
async def list_providers(_: Member) -> list[MailProviderResponse]:
    return [
        MailProviderResponse(
            key=provider.key, display_name=provider.display_name, description=provider.description,
            icon=provider.icon, app_password_url=provider.app_password_url,
        )
        for provider in enabled_providers()
    ]


@router.get("/providers/{provider_key}/form", response_model=Form)
async def provider_form(provider_key: str, _: Member) -> Form:
    if provider_key not in {provider.key for provider in enabled_providers()}:
        raise HTTPException(status_code=404, detail="Mail provider not found")
    return Form(
        form_name=f"Connect {provider_for(provider_key).display_name}",
        submit_path="/connectors/mail/accounts",
        form_inputs=provider_for(provider_key).form(),
    )


@router.post("/test", status_code=status.HTTP_204_NO_CONTENT)
async def test_mailbox(body: MailTestRequest, principal: Member) -> Response:
    """Sign in with what the form holds and store nothing."""
    _limit(principal)
    try:
        if body.provider not in {provider.key for provider in enabled_providers()}:
            raise MailConnectError("That mail provider isn't available.")
        provider = provider_for(body.provider)
        address, password, _name = parse_form(provider, body.values)
        await verify_sign_in(provider, address, password)
    except MailConnectError as error:
        raise HTTPException(status_code=400, detail=str(error)) from error
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/accounts", response_model=MailAccountResponse, status_code=status.HTTP_201_CREATED)
async def connect_mailbox(body: MailConnectRequest, principal: Member) -> MailAccountResponse:
    # A personal mailbox grants nothing to anyone else, so any member may connect one. Sharing is the admin's choice.
    if body.visibility is Visibility.SHARED:
        principal.require(MANAGE_SETTINGS)
    _limit(principal)
    try:
        account = await connect_mail_account(
            account_id=principal.account_id, user_id=principal.user_id, provider_key=body.provider,
            values=body.values, visibility=body.visibility,
        )
    except MailConnectError as error:
        raise HTTPException(status_code=400, detail=str(error)) from error
    return account.to_response(principal.user_id)


@router.get("/accounts", response_model=list[MailAccountResponse])
async def list_mailboxes(principal: Member) -> list[MailAccountResponse]:
    """A member sees their own mailboxes and the shared ones; an admin sees every mailbox in the account (to remove)."""
    accounts = MailAccountRepository().list_all(principal.account_id)
    admin = _is_admin(principal)
    return [account.to_response(principal.user_id) for account in accounts if admin or account.usable_by(principal.user_id)]


def _visible(principal: Principal, mail_account_id: str) -> tuple[MailAccountRepository, MailAccount]:
    """A mailbox the caller may manage, else 404: another member's personal mailbox is not found for a non-admin."""
    repository = MailAccountRepository()
    account = repository.get(principal.account_id, mail_account_id)
    if account is None or not (_is_admin(principal) or account.connected_by == principal.user_id):
        raise HTTPException(status_code=404, detail="Mail account not found")
    return repository, account


@router.patch("/accounts/{mail_account_id}", response_model=MailAccountResponse)
async def update_mailbox(mail_account_id: str, body: MailAccountPatch, principal: Member) -> MailAccountResponse:
    repository, account = _visible(principal, mail_account_id)
    if body.visibility is not None and body.visibility != account.visibility:
        principal.require(MANAGE_SETTINGS)
    return repository.update(account, display_name=body.display_name, visibility=body.visibility).to_response(
        principal.user_id
    )


@router.delete("/accounts/{mail_account_id}", status_code=status.HTTP_204_NO_CONTENT)
async def disconnect_mailbox(mail_account_id: str, principal: Member) -> Response:
    repository, account = _visible(principal, mail_account_id)
    repository.delete(account.account_id, account.mail_account_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)
