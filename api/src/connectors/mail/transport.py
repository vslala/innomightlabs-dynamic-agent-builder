"""IMAP connections to public mail servers only.

A mailbox's host is a destination we open a socket to, so it gets the treatment `common/outbound.py` gives URLs:
resolve it once, refuse it if any address isn't public, and connect to the address that was checked, so a DNS answer
that changes between check and connect can't redirect us. TLS is always on and verified against the host name.
"""

from __future__ import annotations

import imaplib
import socket
import ssl

from src.common.outbound import BlockedDestination, public_addresses, refuse_internal_name
from src.config import settings
from src.connectors.mail.providers.base import ServerEndpoint

#: Mail ports only, so a mailbox can't point the connector at some other public service.
ALLOWED_IMAP_PORTS = frozenset({993})


class MailTransportError(Exception):
    """The server couldn't be reached safely. The message is fixed text, safe to show."""


def checked_address(host: str, port: int) -> str:
    """The one public address to connect to for `host`. Raises MailTransportError for anything else."""
    try:
        refuse_internal_name(host)
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        except socket.gaierror as error:
            raise BlockedDestination(f"Could not resolve {host}") from error
        return public_addresses(host, infos)[0]
    except BlockedDestination as error:
        raise MailTransportError("That mail server address isn't allowed.") from error


class PublicIMAP4_SSL(imaplib.IMAP4_SSL):
    """`IMAP4_SSL` that connects to the checked address and verifies the certificate against the host name."""

    def _create_socket(self, timeout: float | None) -> ssl.SSLSocket:
        address = checked_address(self.host, self.port)
        raw = socket.create_connection((address, self.port), timeout)
        try:
            wrapped: ssl.SSLSocket = self.ssl_context.wrap_socket(raw, server_hostname=self.host)
            return wrapped
        except BaseException:
            raw.close()
            raise


def open_imap(endpoint: ServerEndpoint) -> imaplib.IMAP4:
    """A connected, not yet signed-in IMAP connection to the endpoint."""
    if endpoint.tls != "implicit" or endpoint.port not in ALLOWED_IMAP_PORTS:
        raise MailTransportError("IMAP must use TLS on port 993.")
    # imaplib's own default context doesn't verify certificates; this one does
    context = ssl.create_default_context()
    try:
        return PublicIMAP4_SSL(
            endpoint.host, endpoint.port, ssl_context=context, timeout=settings.mail_socket_timeout_seconds
        )
    except MailTransportError:
        raise
    except (OSError, imaplib.IMAP4.error) as error:
        raise MailTransportError("Couldn't reach the mail server. Check the address and try again.") from error
