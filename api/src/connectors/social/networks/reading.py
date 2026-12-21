"""What every network needs to read statistics back: counting what a response reported, and classifying a failed read.

Reading creates nothing, so unlike posting there is no uncertain outcome: a failure is always safe to retry or report.
"""

from __future__ import annotations

from typing import Any

import httpx

from src.connectors.social.networks.base import PublishError, PublishErrorKind


def count(value: Any) -> int | None:
    """The number a network reported, or None when it reported nothing (a bool is not a count)."""
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def total(rows: list[dict[str, Any]], *fields: str) -> int | None:
    """The fields summed over the rows; None when the network reported none of them, so absence isn't read as zero."""
    reported = [counted for row in rows for field in fields if (counted := count(row.get(field))) is not None]
    return sum(reported) if reported else None


def read_error(response: httpx.Response, network: str, *, forbidden: str) -> PublishError:
    """Classify a refused read. `forbidden` is what a 403 means on this network, in words the person can act on."""
    status = response.status_code
    if status == 401:
        return PublishError(PublishErrorKind.AUTH, f"{network} no longer accepts this sign-in")
    if status == 403:
        return PublishError(PublishErrorKind.REJECTED, forbidden)
    if status == 429:
        return PublishError(PublishErrorKind.RATE_LIMITED, f"{network} is limiting how often statistics can be read")
    if status >= 500:
        return PublishError(PublishErrorKind.TRANSIENT, f"{network} failed while reading statistics ({status})")
    return PublishError(PublishErrorKind.REJECTED, f"{network} refused the statistics request ({status}){_reason(response)}")


def _reason(response: httpx.Response) -> str:
    """The network's own explanation (it names the rejected parameter and carries no secret), so a refusal is fixable."""
    try:
        body = response.json()
    except ValueError:
        return ""
    message = str(body.get("message") or "")[:300] if isinstance(body, dict) else ""
    return f": {message}" if message else ""
