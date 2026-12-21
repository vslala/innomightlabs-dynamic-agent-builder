from __future__ import annotations

from datetime import datetime, timezone
from typing import Optional

from boto3.dynamodb.conditions import Key

from src.config import settings
from src.connectors.mail.models import MailAccount, MailAccountStatus, Visibility
from src.db import get_dynamodb_resource


class MailAccountRepository:
    """
    Key structure (single table):
        pk: Account#{account_id}   sk: MailAccount#{mail_account_id}

    Every read is by account or by id, so there is no index. `mail_account_id` is derived from the member and the
    address, so connecting a mailbox again replaces its item instead of adding another.
    """

    def __init__(self) -> None:
        self.table = get_dynamodb_resource().Table(settings.dynamodb_table)

    def list_all(self, account_id: str) -> list[MailAccount]:
        response = self.table.query(
            KeyConditionExpression=Key("pk").eq(f"Account#{account_id}") & Key("sk").begins_with("MailAccount#")
        )
        accounts = [MailAccount.from_dynamo_item(item) for item in response.get("Items", [])]
        return sorted(accounts, key=lambda account: account.created_at)

    def list_usable(self, account_id: str, user_id: str) -> list[MailAccount]:
        """The mailboxes `user_id`'s agents may use: their own, and the shared ones."""
        return [account for account in self.list_all(account_id) if account.usable_by(user_id)]

    def get(self, account_id: str, mail_account_id: str) -> Optional[MailAccount]:
        item = self.table.get_item(
            Key={"pk": f"Account#{account_id}", "sk": f"MailAccount#{mail_account_id}"}
        ).get("Item")
        return MailAccount.from_dynamo_item(item) if item else None

    def get_usable(self, account_id: str, mail_account_id: str, user_id: str) -> Optional[MailAccount]:
        """None for a mailbox that doesn't exist and for one this member may not use, so the two can't be told apart."""
        account = self.get(account_id, mail_account_id)
        return account if account and account.usable_by(user_id) else None

    def save(self, account: MailAccount) -> MailAccount:
        """Save a connected mailbox. One the member already connected keeps its creation time, visibility and name."""
        existing = self.get(account.account_id, account.mail_account_id)
        if existing:
            account = account.model_copy(update={
                "created_at": existing.created_at,
                "visibility": existing.visibility,
                "display_name": account.display_name or existing.display_name,
                "updated_at": datetime.now(timezone.utc),
            })
        self.table.put_item(Item=account.to_dynamo_item())
        return account

    def update(self, account: MailAccount, *, display_name: str | None, visibility: Visibility | None) -> MailAccount:
        changes: dict[str, object] = {"updated_at": datetime.now(timezone.utc)}
        if display_name is not None:
            changes["display_name"] = display_name.strip()
        if visibility is not None:
            changes["visibility"] = visibility
        updated = account.model_copy(update=changes)
        self.table.update_item(
            Key={"pk": account.pk, "sk": account.sk},
            UpdateExpression="SET display_name = :name, visibility = :visibility, updated_at = :now",
            ConditionExpression="attribute_exists(pk)",
            ExpressionAttributeValues={
                ":name": updated.display_name, ":visibility": updated.visibility.value,
                ":now": updated.updated_at.isoformat() if updated.updated_at else None,
            },
        )
        return updated

    def mark_needs_reconnect(self, account: MailAccount, reason: str) -> None:
        self.table.update_item(
            Key={"pk": account.pk, "sk": account.sk},
            UpdateExpression="SET #status = :status, last_error = :reason, updated_at = :now",
            ExpressionAttributeNames={"#status": "status"},
            ExpressionAttributeValues={
                ":status": MailAccountStatus.NEEDS_RECONNECT.value, ":reason": reason,
                ":now": datetime.now(timezone.utc).isoformat(),
            },
        )

    def delete(self, account_id: str, mail_account_id: str) -> bool:
        response = self.table.delete_item(
            Key={"pk": f"Account#{account_id}", "sk": f"MailAccount#{mail_account_id}"}, ReturnValues="ALL_OLD"
        )
        return bool(response.get("Attributes"))
