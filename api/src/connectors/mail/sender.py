"""Sending one message over SMTP. `smtplib` blocks, so callers run it inside `asyncio.to_thread`.

Every failure says whether the message may have gone: a send is never retried on a guess.
"""

from __future__ import annotations

import logging
import smtplib
from collections.abc import Callable
from email.message import EmailMessage
from email.utils import getaddresses

from src.connectors.mail.auth import auth_for
from src.connectors.mail.compose import mailboxes
from src.connectors.mail.models import MailAccount
from src.connectors.mail.providers import provider_for
from src.connectors.mail.providers.base import ServerEndpoint
from src.connectors.mail.session import MailAuthError, MailError
from src.connectors.mail.transport import MailTransportError, open_smtp

log = logging.getLogger(__name__)

UNREACHABLE = (
    "Couldn't reach the mail server to send, so nothing was sent. The server this runs on may block outgoing mail. "
    "Save the email as a draft with create_draft instead."
)
OUTCOME_UNKNOWN = "Sending failed partway, so it may or may not have gone. Check the Sent folder before trying again."


def send_message(
    account: MailAccount, message: EmailMessage, connect: Callable[[ServerEndpoint], smtplib.SMTP] | None = None
) -> int:
    """Send `message` to everyone in its To, Cc and Bcc. Returns how many recipients the server refused."""
    recipients = [
        address
        for _, address in getaddresses([box for header in ("To", "Cc", "Bcc") for box in mailboxes(message, header)])
    ]
    if not recipients:
        raise MailError("The email has no recipient.")
    try:
        smtp = (connect or open_smtp)(provider_for(account.provider).smtp)
    except MailTransportError:
        raise MailError(UNREACHABLE) from None
    try:
        try:
            auth_for(account.auth_method).smtp_login(smtp, account.credentials())
        except smtplib.SMTPAuthenticationError:
            raise MailAuthError("The mailbox password was rejected. Reconnect it on the Connectors page.") from None
        except (smtplib.SMTPException, OSError):
            raise MailError("Couldn't sign in to send, so nothing was sent. Try again in a moment.") from None
        try:
            refused = smtp.send_message(message, from_addr=account.address, to_addrs=recipients)
        except (smtplib.SMTPRecipientsRefused, smtplib.SMTPSenderRefused):
            raise MailError("The mail server refused the sender or every recipient, so nothing was sent.") from None
        except (smtplib.SMTPException, OSError):
            raise MailError(OUTCOME_UNKNOWN) from None
        return len(refused)
    finally:
        try:
            smtp.quit()
        except Exception:  # best effort: the connection may already be gone
            log.debug("SMTP quit failed")
