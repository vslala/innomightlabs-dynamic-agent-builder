from __future__ import annotations

from collections.abc import Iterator
from typing import Any

from boto3.dynamodb.conditions import Key

from src.artifacts.models import Artifact
from src.config import settings
from src.db import get_dynamodb_resource


class ArtifactRepository:
    """Artifacts in their member's partition (`Account#{aid}#Member#{uid}`), found by id through gsi2."""

    def __init__(self):
        self.dynamodb = get_dynamodb_resource()
        self.table = self.dynamodb.Table(settings.dynamodb_table)

    def save(self, artifact: Artifact) -> Artifact:
        self.table.put_item(Item=artifact.to_dynamo_item())
        return artifact

    def find_by_id(self, partition: str, artifact_id: str) -> Artifact | None:
        response = self.table.query(
            IndexName="gsi2",
            KeyConditionExpression=Key("gsi2_pk").eq(f"Artifact#{artifact_id}") & Key("gsi2_sk").eq(partition),
            Limit=1,
        )
        items = response.get("Items", [])
        return Artifact.from_dynamo_item(items[0]) if items else None

    def delete(self, artifact: Artifact) -> None:
        self.table.delete_item(Key={"pk": artifact.pk, "sk": artifact.sk})

    def iter_in(self, partition: str) -> Iterator[Artifact]:
        """Every artifact in the partition, however many pages that takes."""
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(partition) & Key("sk").begins_with("Artifact#")
        }
        while True:
            response = self.table.query(**query)
            for item in response.get("Items", []):
                yield Artifact.from_dynamo_item(item)
            if "LastEvaluatedKey" not in response:
                return
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]

    def list_in(self, partition: str, limit: int = 50) -> list[Artifact]:
        response = self.table.query(
            KeyConditionExpression=Key("pk").eq(partition) & Key("sk").begins_with("Artifact#"),
            ScanIndexForward=False,
            Limit=max(1, min(100, limit)),
        )
        return [Artifact.from_dynamo_item(item) for item in response.get("Items", [])]
