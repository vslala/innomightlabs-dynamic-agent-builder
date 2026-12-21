"""Message ids and Gmail's search dialect."""

from __future__ import annotations

from datetime import date

import pytest

from src.connectors.mail import mutf7, refs
from src.connectors.mail.providers.base import MailSearch
from src.connectors.mail.providers.search import GmailRawSearch
from src.connectors.mail.refs import MessageRef


def test_a_message_id_round_trips_its_folder_uidvalidity_and_uid():
    ref = MessageRef("[Gmail]/All Mail", 1234567, 42)
    assert refs.decode(refs.encode(ref)) == ref


@pytest.mark.parametrize("value", ["", "42", "m_", "m_!!!", "m_" + "QQ", "x_W10", "m_W10"])
def test_anything_that_is_not_an_issued_id_is_refused_with_fixed_text(value: str):
    with pytest.raises(ValueError, match="Unknown message id"):
        refs.decode(value)


def test_ids_with_the_wrong_shape_are_refused():
    import base64
    import json

    for payload in (["INBOX", 1], ["INBOX", "x", 3], [1, 2, 3], ["INBOX", 1, 0], {"a": 1}):
        forged = "m_" + base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip("=")
        with pytest.raises(ValueError):
            refs.decode(forged)


@pytest.mark.parametrize("name", ["INBOX", "Entwürfe", "日本語", "A&B", "Sent/2026 & more"])
def test_folder_names_survive_imaps_modified_utf7(name: str):
    assert mutf7.decode(mutf7.encode(name)) == name


def test_modified_utf7_matches_the_rfc_examples():
    assert mutf7.encode("Entwürfe") == "Entw&APw-rfe"
    assert mutf7.decode("&Jjo-") == "☺"
    assert mutf7.encode("A&B") == "A&-B"


def test_an_empty_search_asks_for_everything():
    assert GmailRawSearch().query(MailSearch()).args == ("ALL",)


def test_every_field_becomes_a_gmail_term():
    query = GmailRawSearch().query(MailSearch(
        text="invoice", from_email="bob@example.com", to_email="me@example.com", subject="March",
        since=date(2026, 5, 1), before=date(2026, 5, 7), newer_than="7d", older_than="1y",
        unread=True, has_attachment=True,
    ))
    assert query.literal is None
    assert query.args[0] == "X-GM-RAW"
    assert query.args[1] == (
        '"invoice after:2026/05/01 before:2026/05/07 newer_than:7d older_than:1y '
        'from:\\"bob@example.com\\" to:\\"me@example.com\\" subject:\\"March\\" has:attachment is:unread"'
    )


def test_quotes_and_backslashes_in_search_text_are_escaped():
    query = GmailRawSearch().query(MailSearch(text='say "hi" \\ there'))
    assert query.args[1] == '"say \\"hi\\" \\\\ there"'


def test_non_ascii_search_text_travels_as_an_imap_literal():
    query = GmailRawSearch().query(MailSearch(text="Müller Rechnung"))
    assert query.args == ("CHARSET", "UTF-8", "X-GM-RAW")
    assert query.literal == "Müller Rechnung".encode()


@pytest.mark.parametrize("text", ["a\r\nb", "a\nb", "a\rb"])
def test_line_breaks_in_a_search_are_refused(text: str):
    with pytest.raises(ValueError, match="line breaks"):
        GmailRawSearch().query(MailSearch(text=text))


@pytest.mark.parametrize("value", ["7", "d7", "7days", "-1d", "7d OR in:trash"])
def test_a_relative_bound_must_look_like_7d_2m_1y(value: str):
    with pytest.raises(ValueError, match="newer_than"):
        GmailRawSearch().query(MailSearch(newer_than=value))
