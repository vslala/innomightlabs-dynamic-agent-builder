from __future__ import annotations

import re
from datetime import date, datetime
from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, model_validator

from src.connectors.mail import refs
from src.connectors.mail.compose import ComposeRequest
from src.connectors.mail.providers.base import MailSearch
from src.connectors.mail.refs import MessageRef

MAX_PAGE_SIZE = 50
DEFAULT_PAGE_SIZE = 10
MAX_BATCH_SIZE = 100

Text = Annotated[str, StringConstraints(strip_whitespace=True)]
Id = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]
_RELATIVE = re.compile(r"^\d{1,4}[dmy]$")


def _day(value: str, name: str) -> date | None:
    if not value:
        return None
    try:
        return datetime.strptime(value.replace("/", "-"), "%Y-%m-%d").date()
    except ValueError:
        raise ValueError(f"{name} must be a date like 2026-05-01") from None


class SearchRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    query: Text = ""
    folder: Text = "inbox"
    page_size: int = DEFAULT_PAGE_SIZE
    recent_20: bool = False
    page_token: Text = ""
    start_date: Text = ""
    end_date: Text = ""
    newer_than: Text = ""
    older_than: Text = ""
    from_email: Text = ""
    to_email: Text = ""
    subject: Text = ""
    has_attachment: bool = False
    is_unread: bool = False

    @model_validator(mode="after")
    def normalize(self) -> "SearchRequest":
        if self.recent_20:
            self.page_size = 20
        self.page_size = max(1, min(MAX_PAGE_SIZE, int(self.page_size or DEFAULT_PAGE_SIZE)))
        for name in ("newer_than", "older_than"):
            value = getattr(self, name)
            if value and not _RELATIVE.match(value):
                raise ValueError(f"{name} must look like 7d, 2m or 1y")
        return self

    def to_search(self) -> MailSearch:
        return MailSearch(
            text=self.query, from_email=self.from_email, to_email=self.to_email, subject=self.subject,
            since=_day(self.start_date, "start_date"), before=_day(self.end_date, "end_date"),
            newer_than=self.newer_than, older_than=self.older_than,
            unread=self.is_unread, has_attachment=self.has_attachment,
        )

    def page_ref(self) -> MessageRef | None:
        return refs.decode(self.page_token) if self.page_token else None


class MessageRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    message_id: Id

    def ref(self) -> MessageRef:
        return refs.decode(self.message_id)


class BatchRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    message_ids: list[Id] = Field(min_length=1, max_length=MAX_BATCH_SIZE)

    def refs(self) -> list[MessageRef]:
        return [refs.decode(value) for value in dict.fromkeys(self.message_ids)]


class DraftRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    draft_id: Id

    def ref(self) -> MessageRef:
        return refs.decode(self.draft_id)


class UpdateDraftRequest(ComposeRequest):
    draft_id: Id

    def ref(self) -> MessageRef:
        return refs.decode(self.draft_id)
