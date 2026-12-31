"""How we sign in to a mailbox. One strategy per method; `auth_for` picks one by key.

Only an app password is built. OAuth (XOAUTH2, for Microsoft) is the next strategy: it adds an entry to `AUTH_METHODS`
and token fields to `MailCredentials`, and nothing else changes.
"""

from __future__ import annotations

import imaplib
import smtplib
from typing import Protocol

from src.connectors.mail.models import MailCredentials


class MailAuth(Protocol):
    key: str

    def imap_login(self, imap: imaplib.IMAP4, credentials: MailCredentials) -> None: ...

    def smtp_login(self, smtp: smtplib.SMTP, credentials: MailCredentials) -> None: ...


class PasswordAuth:
    """An app password, sent only over the connection the transport has already encrypted."""

    key = "app_password"

    def imap_login(self, imap: imaplib.IMAP4, credentials: MailCredentials) -> None:
        imap.login(credentials.username, credentials.secret)

    def smtp_login(self, smtp: smtplib.SMTP, credentials: MailCredentials) -> None:
        smtp.login(credentials.username, credentials.secret)


#: Every way to sign in. Add new methods here.
AUTH_METHODS: tuple[MailAuth, ...] = (PasswordAuth(),)


def auth_for(key: str) -> MailAuth:
    for method in AUTH_METHODS:
        if method.key == key:
            return method
    raise ValueError(f"Unknown mail sign-in method: {key}")
