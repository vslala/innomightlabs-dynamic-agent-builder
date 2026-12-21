"""Every mail provider, one strategy each. `provider_for` is the only place a key becomes a provider."""

from __future__ import annotations

from src.config import settings
from src.connectors.mail.providers import gmail
from src.connectors.mail.providers.base import MailProvider

#: Every provider, in the order the connect dialog lists them. Add new ones here.
PROVIDERS: tuple[MailProvider, ...] = (gmail.PROVIDER,)


def provider_for(key: str) -> MailProvider:
    for provider in PROVIDERS:
        if provider.key == key:
            return provider
    raise ValueError(f"Unknown mail provider: {key}")


def enabled_providers() -> list[MailProvider]:
    """The providers offered for new connections: all, less any `MAIL_PROVIDERS_DISABLED` names. Existing mailboxes of a
    disabled provider keep working."""
    disabled = {key.strip() for key in settings.mail_providers_disabled.split(",") if key.strip()}
    return [provider for provider in PROVIDERS if provider.key not in disabled]
