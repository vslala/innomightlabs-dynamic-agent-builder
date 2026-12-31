"""What a valid outgoing email is, and how it becomes a MIME message."""

from __future__ import annotations

import re
from email import policy
from email.message import EmailMessage
from email.parser import HeaderParser
from email.utils import formatdate, getaddresses, make_msgid

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class ComposeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    to: list[str] = Field(default_factory=list, max_length=100)
    cc: list[str] = Field(default_factory=list, max_length=100)
    bcc: list[str] = Field(default_factory=list, max_length=100)
    subject: str = Field(max_length=998)
    body: str = Field(max_length=1_000_000)
    html_body: str | None = Field(default=None, max_length=1_000_000)

    @field_validator("subject")
    @classmethod
    def validate_subject(cls, value: str) -> str:
        if any(ord(char) < 32 or ord(char) == 127 for char in value):
            raise ValueError("subject must not contain control characters")
        return value

    @field_validator("to", "cc", "bcc")
    @classmethod
    def validate_recipients(cls, values: list[str]) -> list[str]:
        for value in values:
            if not value.strip() or len(value) > 998 or any(ord(char) < 32 or ord(char) == 127 for char in value):
                raise ValueError("invalid recipient")
            header = HeaderParser(policy=policy.default).parsestr(f"To: {value}\n\n")["To"]
            if header.defects or len(header.addresses) != 1 or any(
                group.display_name is not None for group in header.groups
            ):
                raise ValueError("each recipient must be a single mailbox")
            address = header.addresses[0]
            # Unicode display names are supported, but SMTPUTF8 mailboxes are not.
            if not address.username or not address.addr_spec.isascii() or not re.fullmatch(
                r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+",
                address.domain,
            ):
                raise ValueError("recipient must have a valid ASCII mailbox and domain")
        return values

    @model_validator(mode="after")
    def require_recipient(self) -> "ComposeRequest":
        if not (self.to or self.cc or self.bcc):
            raise ValueError("at least one recipient is required")
        return self


def build_message(request: ComposeRequest, *, sender: str | None) -> EmailMessage:
    """Bcc stays in the message so a draft keeps it; SMTP leaves that header out of what it transmits. Without a
    sender, the headers that name one are left for the server to add."""
    message = EmailMessage(policy=policy.SMTP)
    if sender:
        message["From"] = sender
    for header, recipients in (("To", request.to), ("Cc", request.cc), ("Bcc", request.bcc)):
        if recipients:
            message[header] = ", ".join(recipients)
    message["Subject"] = request.subject
    if sender:
        message["Date"] = formatdate(localtime=False)
        message["Message-ID"] = make_msgid(domain=sender.rsplit("@", 1)[-1])
    message.set_content(request.body)
    if request.html_body is not None:
        message.add_alternative(request.html_body, subtype="html")
    return message


def mailboxes(message: EmailMessage, header: str) -> list[str]:
    """The addresses in a header, each as `Name <address>` or the bare address."""
    values = [str(value) for value in message.get_all(header, [])]
    return [f"{name} <{address}>" if name else address for name, address in getaddresses(values) if address]
