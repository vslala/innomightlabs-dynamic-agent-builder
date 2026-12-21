"""Mailboxes an InnomightLabs account has connected, for agents to read and send mail through."""

from __future__ import annotations

import hashlib
import json
from datetime import datetime, timezone
from enum import Enum
from typing import Any, Optional

from pydantic import BaseModel, Field

from src.crypto import decrypt
from src.utils.dynamodb import convert_decimals


class Visibility(str, Enum):
    #: Only agents and automations owned by whoever connected it may use it
    PERSONAL = "personal"
    #: Every agent in the account may use it (a team inbox such as support@)
    SHARED = "shared"


class MailAccountStatus(str, Enum):
    ACTIVE = "active"
    #: The server refused the password: the person has to connect again.
    NEEDS_RECONNECT = "needs_reconnect"


class MailCredentials(BaseModel):
    """What signs in to the mailbox. Never log or return it."""

    username: str
    secret: str


def mail_account_id_for(account_id: str, provider: str, address: str, connected_by: str) -> str:
    """The same member connecting the same mailbox again gets the same id, so it updates in place. The member is part
    of it so a colleague connecting the same address can't take over (or replace the password of) this one."""
    digest = hashlib.sha256(f"{account_id}\n{provider}\n{address}\n{connected_by}".encode()).hexdigest()
    return digest[:20]


class MailAccountResponse(BaseModel):
    mail_account_id: str
    provider: str
    address: str
    display_name: str
    visibility: Visibility
    #: Whether the caller is the member who connected it (who may disconnect it, besides admins)
    connected_by_me: bool
    status: MailAccountStatus
    last_error: Optional[str] = None
    created_at: datetime


class MailAccount(BaseModel):
    """One mailbox. Keys: `pk=Account#{account_id}`, `sk=MailAccount#{mail_account_id}`."""

    account_id: str
    mail_account_id: str
    #: `MailProvider.key`
    provider: str
    #: `MailAuth.key`
    auth_method: str
    #: Lower-cased; also the SMTP From
    address: str
    display_name: str = ""
    visibility: Visibility = Visibility.PERSONAL
    #: The user_id of whoever connected it
    connected_by: str
    #: Fernet-encrypted `MailCredentials` JSON
    encrypted_credentials: str
    status: MailAccountStatus = MailAccountStatus.ACTIVE
    #: One of the fixed messages in `connect.py`, never text a server sent
    last_error: Optional[str] = None
    created_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))
    updated_at: Optional[datetime] = None

    @property
    def pk(self) -> str:
        return f"Account#{self.account_id}"

    @property
    def sk(self) -> str:
        return f"MailAccount#{self.mail_account_id}"

    def usable_by(self, user_id: str) -> bool:
        return self.visibility is Visibility.SHARED or self.connected_by == user_id

    def credentials(self) -> MailCredentials:
        return MailCredentials.model_validate(json.loads(decrypt(self.encrypted_credentials)))

    def to_dynamo_item(self) -> dict[str, Any]:
        return {
            "pk": self.pk,
            "sk": self.sk,
            "entity_type": "MailAccount",
            "account_id": self.account_id,
            "mail_account_id": self.mail_account_id,
            "provider": self.provider,
            "auth_method": self.auth_method,
            "address": self.address,
            "display_name": self.display_name,
            "visibility": self.visibility.value,
            "connected_by": self.connected_by,
            "encrypted_credentials": self.encrypted_credentials,
            "status": self.status.value,
            "last_error": self.last_error,
            "created_at": self.created_at.isoformat(),
            "updated_at": self.updated_at.isoformat() if self.updated_at else None,
        }

    @classmethod
    def from_dynamo_item(cls, item: dict[str, Any]) -> "MailAccount":
        item = convert_decimals(item)
        return cls(
            account_id=item["account_id"],
            mail_account_id=item["mail_account_id"],
            provider=item["provider"],
            auth_method=item["auth_method"],
            address=item["address"],
            display_name=item.get("display_name", ""),
            visibility=Visibility(item.get("visibility", Visibility.PERSONAL.value)),
            connected_by=item["connected_by"],
            encrypted_credentials=item["encrypted_credentials"],
            status=MailAccountStatus(item.get("status", MailAccountStatus.ACTIVE.value)),
            last_error=item.get("last_error"),
            created_at=datetime.fromisoformat(item["created_at"]),
            updated_at=datetime.fromisoformat(item["updated_at"]) if item.get("updated_at") else None,
        )

    def to_response(self, viewer_user_id: str) -> MailAccountResponse:
        return MailAccountResponse(
            mail_account_id=self.mail_account_id,
            provider=self.provider,
            address=self.address,
            display_name=self.display_name,
            visibility=self.visibility,
            connected_by_me=self.connected_by == viewer_user_id,
            status=self.status,
            last_error=self.last_error,
            created_at=self.created_at,
        )
