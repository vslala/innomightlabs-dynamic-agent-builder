"""Search dialects: how a `MailSearch` becomes `UID SEARCH` arguments for one kind of server."""

from __future__ import annotations

import re
from datetime import date

from src.connectors.mail.providers.base import MailSearch, SearchQuery

_RELATIVE = re.compile(r"^\d{1,4}[dmy]$")


def _gmail_date(value: date) -> str:
    return value.strftime("%Y/%m/%d")


def _quote(value: str) -> str:
    """A Gmail search value in double quotes, as the Gmail skill quotes them."""
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


class GmailRawSearch:
    """Gmail's own search syntax through `X-GM-RAW`, so `from:x has:attachment newer_than:7d` works as typed."""

    def query(self, search: MailSearch) -> SearchQuery:
        terms: list[str] = []
        if search.text:
            terms.append(search.text)
        if search.since:
            terms.append(f"after:{_gmail_date(search.since)}")
        if search.before:
            terms.append(f"before:{_gmail_date(search.before)}")
        for operator, value in (("newer_than", search.newer_than), ("older_than", search.older_than)):
            if value:
                if not _RELATIVE.match(value):
                    raise ValueError(f"{operator} must look like 7d, 2m or 1y")
                terms.append(f"{operator}:{value}")
        if search.from_email:
            terms.append(f"from:{_quote(search.from_email)}")
        if search.to_email:
            terms.append(f"to:{_quote(search.to_email)}")
        if search.subject:
            terms.append(f"subject:{_quote(search.subject)}")
        if search.has_attachment:
            terms.append("has:attachment")
        if search.unread:
            terms.append("is:unread")
        raw = " ".join(terms)
        if not raw:
            return SearchQuery(("ALL",))
        if "\r" in raw or "\n" in raw:
            raise ValueError("A search can't contain line breaks")
        if raw.isascii():
            escaped = raw.replace("\\", "\\\\").replace('"', '\\"')
            return SearchQuery(("X-GM-RAW", f'"{escaped}"'))
        # Non-ASCII text can't go in a quoted string: send it as a literal, the last argument
        return SearchQuery(("CHARSET", "UTF-8", "X-GM-RAW"), literal=raw.encode("utf-8"))
