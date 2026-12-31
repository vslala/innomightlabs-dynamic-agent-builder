"""What a valid outgoing email is, and the message it becomes."""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from src.connectors.mail.compose import ComposeRequest, build_message, mailboxes

COMPOSE = {
    "to": ['"Zoë, Team" <zoe@example.com>'],
    "cc": ["Renée <renee@example.com>"],
    "bcc": ["private@example.com"],
    "subject": "Résumé — こんにちは",
    "body": "Hello Zoë\nこんにちは",
    "html_body": "<p>Hello Zoë — こんにちは</p>",
}


def test_the_message_carries_every_field_with_unicode_intact():
    message = build_message(ComposeRequest.model_validate(COMPOSE), sender="me@gmail.com")

    assert str(message["Subject"]) == COMPOSE["subject"] and message["From"] == "me@gmail.com"
    assert message["To"].addresses[0].display_name == "Zoë, Team"
    assert mailboxes(message, "Bcc") == ["private@example.com"]
    assert message["Date"] and str(message["Message-ID"]).endswith("@gmail.com>")
    assert message.get_content_type() == "multipart/alternative"
    assert message.get_body(preferencelist=("html",)).get_content().strip() == COMPOSE["html_body"]


@pytest.mark.parametrize("field", ["to", "cc", "bcc"])
@pytest.mark.parametrize("recipient", [
    "", "not-an-email", "a@example.com\r\nBcc: injected@example.com",
    "a@example.com\x00", "a@example.com, b@example.com", "a@", "a@@example.com",
    "a@example..com", "a@-example.com", "Group: a@example.com;", "é@example.com",
    "a@example.com garbage", "<a@example.com", "a example@example.com",
])
def test_invalid_recipients_are_rejected(field: str, recipient: str):
    with pytest.raises(ValidationError):
        ComposeRequest.model_validate({**COMPOSE, field: [recipient]})


@pytest.mark.parametrize("change", [
    {"to": [], "cc": [], "bcc": []}, {"to": "a@example.com"}, {"subject": "Hello\nBcc: secret"},
    {"subject": "Hello\rthere"}, {"subject": "Hello\x7f"}, {"body": None},
    {"from": "spoof@example.com"}, {"From": "spoof@example.com"}, {"attachments": []},
    {"thread_id": "thread-1"}, {"to": ["a@example.com"] * 101},
])
def test_invalid_emails_are_rejected(change: dict):
    with pytest.raises(ValidationError):
        ComposeRequest.model_validate({**COMPOSE, **change})
