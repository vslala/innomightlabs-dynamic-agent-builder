"""What a mail provider is: where its servers are and how they behave. One strategy per provider; nothing outside
this package names one."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from typing import Literal, Protocol

from src.form_models import FormInput


@dataclass(frozen=True)
class ServerEndpoint:
    host: str
    port: int
    #: "implicit": TLS from the first byte (IMAP 993, SMTP 465). "starttls": plain, then upgraded (SMTP 587) and
    #: refused if the server doesn't offer it. There is no plain-text mode.
    tls: Literal["implicit", "starttls"]


@dataclass(frozen=True)
class FolderNames:
    """Fallbacks for servers that don't flag their special folders (RFC 6154 SPECIAL-USE). Flags win when present."""

    drafts: str = "Drafts"
    sent: str = "Sent"
    trash: str = "Trash"
    #: None: the provider has no archive folder
    archive: str | None = "Archive"


@dataclass(frozen=True)
class MailSearch:
    """What to search for, in no provider's terms. Each provider's `SearchDialect` turns it into a query."""

    text: str = ""
    from_email: str = ""
    to_email: str = ""
    subject: str = ""
    since: date | None = None
    before: date | None = None
    #: Relative bounds such as "7d", "2m", "1y"
    newer_than: str = ""
    older_than: str = ""
    unread: bool = False
    has_attachment: bool = False


@dataclass(frozen=True)
class SearchQuery:
    """The arguments of `UID SEARCH`, already quoted. `literal` is text sent as an IMAP literal as the last argument,
    which is how a query with non-ASCII characters has to travel."""

    args: tuple[str, ...]
    literal: bytes | None = None


class SearchDialect(Protocol):
    def query(self, search: MailSearch) -> SearchQuery: ...


class MailProvider(Protocol):
    #: Stable id stored on `MailAccount.provider`; never rename it
    key: str
    display_name: str
    description: str
    icon: str
    #: Where the person creates an app password, linked beside the password field
    app_password_url: str | None
    #: Keys of `AUTH_METHODS` this provider accepts; the first is the default
    auth_methods: tuple[str, ...]
    imap: ServerEndpoint
    smtp: ServerEndpoint
    folders: FolderNames
    search: SearchDialect
    #: Gmail files a relayed message under Sent itself; other servers need us to append the copy
    smtp_saves_sent_copy: bool
    #: Gmail labels: archiving is leaving the inbox, and the message stays in All Mail
    archive_by_leaving_inbox: bool

    def form(self) -> list[FormInput]:
        """The connect form."""
        ...

    def username_for(self, address: str) -> str:
        """The name to sign in with, from the mailbox address."""
        ...
