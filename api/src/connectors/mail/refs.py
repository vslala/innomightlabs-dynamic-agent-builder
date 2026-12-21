"""Message ids the agent sees.

An IMAP UID names a message only inside one folder, and only while the folder's UIDVALIDITY stays the same. So the
agent gets one opaque string carrying all three, and every action checks the UIDVALIDITY it was issued under.
"""

from __future__ import annotations

import base64
import json
from dataclasses import dataclass

PREFIX = "m_"
OUT_OF_DATE = "This message id is out of date; search again."


@dataclass(frozen=True)
class MessageRef:
    folder: str
    uidvalidity: int
    uid: int


def encode(ref: MessageRef) -> str:
    raw = json.dumps([ref.folder, ref.uidvalidity, ref.uid], separators=(",", ":")).encode()
    return PREFIX + base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def decode(value: str) -> MessageRef:
    """Raises ValueError for anything that isn't an id this module issued."""
    try:
        if not value.startswith(PREFIX):
            raise ValueError
        payload = value[len(PREFIX):]
        folder, uidvalidity, uid = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if not (isinstance(folder, str) and isinstance(uidvalidity, int) and isinstance(uid, int) and uid > 0):
            raise ValueError
        return MessageRef(folder, uidvalidity, uid)
    except Exception:
        raise ValueError("Unknown message id; search again.") from None
