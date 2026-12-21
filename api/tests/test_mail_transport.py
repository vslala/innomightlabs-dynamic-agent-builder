"""A mailbox's host may only be a public mail server, reached over verified TLS."""

from __future__ import annotations

import socket
import ssl

import pytest

from src.connectors.mail import transport
from src.connectors.mail.providers.base import ServerEndpoint
from src.connectors.mail.transport import MailTransportError


def _infos(*addresses: str, port: int = 993) -> list[tuple]:
    return [(socket.AF_INET6 if ":" in a else socket.AF_INET, socket.SOCK_STREAM, 6, "", (a, port)) for a in addresses]


@pytest.mark.parametrize(
    "address", ["127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.4.27", "169.254.169.254", "100.64.0.1", "::1", "fd00::1"]
)
def test_a_host_that_resolves_to_a_non_public_address_is_refused(monkeypatch, address: str):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *args, **kwargs: _infos(address))
    with pytest.raises(MailTransportError, match="isn't allowed"):
        transport.checked_address("imap.example.com", 993)


def test_one_private_address_among_public_ones_refuses_the_host(monkeypatch):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *args, **kwargs: _infos("93.184.215.14", "10.0.0.5"))
    with pytest.raises(MailTransportError):
        transport.checked_address("imap.example.com", 993)


@pytest.mark.parametrize("host", ["localhost", "api.railway.internal", "printer.local", "app.localhost"])
def test_internal_names_are_refused_without_resolving(monkeypatch, host: str):
    def resolving(*args, **kwargs):
        raise AssertionError("must not resolve an internal name")

    monkeypatch.setattr(socket, "getaddrinfo", resolving)
    with pytest.raises(MailTransportError):
        transport.checked_address(host, 993)


def test_an_unresolvable_host_is_refused(monkeypatch):
    def failing(*args, **kwargs):
        raise socket.gaierror("no such host")

    monkeypatch.setattr(socket, "getaddrinfo", failing)
    with pytest.raises(MailTransportError):
        transport.checked_address("nope.example.com", 993)


def test_a_public_host_gives_the_address_that_was_checked(monkeypatch):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *args, **kwargs: _infos("93.184.215.14"))
    assert transport.checked_address("imap.example.com", 993) == "93.184.215.14"


def test_the_socket_goes_to_the_checked_address_and_the_certificate_is_checked_against_the_host_name(monkeypatch):
    connected: list[tuple] = []
    wrapped: list[tuple] = []

    class Raw:
        def close(self) -> None: ...

    class Context:
        def wrap_socket(self, sock, server_hostname):
            wrapped.append((sock, server_hostname))
            return sock

    monkeypatch.setattr(socket, "getaddrinfo", lambda *args, **kwargs: _infos("93.184.215.14"))
    monkeypatch.setattr(socket, "create_connection", lambda address, timeout=None: connected.append(address) or Raw())
    connection = object.__new__(transport.PublicIMAP4_SSL)
    connection.host, connection.port, connection.ssl_context = "imap.example.com", 993, Context()

    connection._create_socket(5)

    assert connected == [("93.184.215.14", 993)]
    assert wrapped[0][1] == "imap.example.com"


def test_imaps_default_context_does_not_verify_so_ours_does(monkeypatch):
    """`imaplib.IMAP4_SSL` defaults to an unverified context; open_imap must pass one that checks the certificate."""
    seen: dict = {}

    class Fake:
        def __init__(self, host, port, *, ssl_context, timeout):
            seen.update(host=host, port=port, context=ssl_context, timeout=timeout)

    monkeypatch.setattr(transport, "PublicIMAP4_SSL", Fake)
    transport.open_imap(ServerEndpoint("imap.gmail.com", 993, "implicit"))
    assert seen["context"].verify_mode == ssl.CERT_REQUIRED
    assert seen["context"].check_hostname is True
    assert seen["timeout"] > 0


@pytest.mark.parametrize(
    "endpoint",
    [ServerEndpoint("imap.example.com", 143, "implicit"), ServerEndpoint("imap.example.com", 5432, "implicit"),
     ServerEndpoint("imap.example.com", 993, "starttls")],
)
def test_only_tls_on_the_imap_port_is_allowed(endpoint: ServerEndpoint):
    with pytest.raises(MailTransportError, match="993"):
        transport.open_imap(endpoint)


def test_a_connection_failure_is_reported_in_fixed_words(monkeypatch):
    class Failing:
        def __init__(self, *args, **kwargs):
            raise ConnectionRefusedError("secret detail about 10.0.0.1")

    monkeypatch.setattr(transport, "PublicIMAP4_SSL", Failing)
    with pytest.raises(MailTransportError) as error:
        transport.open_imap(ServerEndpoint("imap.gmail.com", 993, "implicit"))
    assert "10.0.0.1" not in str(error.value)
