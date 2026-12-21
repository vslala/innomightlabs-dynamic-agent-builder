"""Connecting a mailbox: check the address and password against the server, then keep them encrypted.

Nothing is stored unless the server accepted the sign-in, so a saved mailbox is known to work when it is saved. Every
failure is one of a few fixed messages: a server's own reply can echo the address back, so it is never shown or logged.
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from email.utils import parseaddr
from typing import Any

from src.connectors.mail.models import MailAccount, MailCredentials, Visibility, mail_account_id_for
from src.connectors.mail.providers import enabled_providers, provider_for
from src.connectors.mail.providers.base import MailProvider
from src.connectors.mail.repository import MailAccountRepository
from src.connectors.mail.session import MailAuthError, MailError, MailSession
from src.crypto import encrypt

log = logging.getLogger(__name__)

MAX_ADDRESS_LENGTH = 254
MAX_NAME_LENGTH = 80


class MailConnectError(ValueError):
    """The mailbox couldn't be connected; the message is fixed text, safe to show."""


def parse_form(provider: MailProvider, values: dict[str, Any]) -> tuple[str, str, str]:
    """(address, password, display_name) from the connect form, or MailConnectError."""
    address = str(values.get("address") or "").strip().lower()
    _, parsed = parseaddr(address)
    local, _, domain = parsed.partition("@")
    if (
        parsed != address or not local or "." not in domain or len(address) > MAX_ADDRESS_LENGTH
        or not address.isascii() or any(ord(char) < 33 for char in address)
    ):
        raise MailConnectError("Enter the mailbox's email address.")
    # Providers show app passwords in groups ("abcd efgh ijkl mnop"); the spaces aren't part of the password
    password = "".join(str(values.get("password") or "").split())
    if not password:
        raise MailConnectError("Enter the app password.")
    display_name = " ".join(str(values.get("display_name") or "").split())[:MAX_NAME_LENGTH]
    return address, password, display_name


def _sign_in_and_list(provider: MailProvider, address: str, password: str) -> None:
    """Blocking: sign in and list folders, so IMAP being switched off is found now rather than on first use."""
    probe = MailAccount(
        account_id="check", mail_account_id="check", provider=provider.key, auth_method=provider.auth_methods[0],
        address=address, connected_by="check",
        encrypted_credentials=encrypt(MailCredentials(username=provider.username_for(address), secret=password).model_dump_json()),
    )
    with MailSession.open(probe) as session:
        session.list_folders()


async def verify_sign_in(provider: MailProvider, address: str, password: str) -> None:
    try:
        await asyncio.to_thread(_sign_in_and_list, provider, address, password)
    except MailAuthError:
        raise MailConnectError(
            f"{provider.display_name} didn't accept the address or app password. Check both, and that IMAP access is "
            "turned on for the mailbox."
        ) from None
    except MailError as error:
        raise MailConnectError(str(error)) from None
    except Exception as error:  # never include its text: it could carry the address
        log.warning("Mail sign-in check failed for %s: %s", provider.key, type(error).__name__)
        raise MailConnectError("Couldn't reach the mail server. Try again in a moment.") from None


async def connect_mail_account(
    *, account_id: str, user_id: str, provider_key: str, values: dict[str, Any], visibility: Visibility,
    repository: MailAccountRepository | None = None,
) -> MailAccount:
    if provider_key not in {provider.key for provider in enabled_providers()}:
        raise MailConnectError("That mail provider isn't available.")
    provider = provider_for(provider_key)
    address, password, display_name = parse_form(provider, values)
    await verify_sign_in(provider, address, password)
    credentials = MailCredentials(username=provider.username_for(address), secret=password)
    account = MailAccount(
        account_id=account_id,
        mail_account_id=mail_account_id_for(account_id, provider.key, address, user_id),
        provider=provider.key,
        auth_method=provider.auth_methods[0],
        address=address,
        display_name=display_name,
        visibility=visibility,
        connected_by=user_id,
        encrypted_credentials=encrypt(json.dumps(credentials.model_dump())),
        created_at=datetime.now(timezone.utc),
    )
    return (repository or MailAccountRepository()).save(account)
