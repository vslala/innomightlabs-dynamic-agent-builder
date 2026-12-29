"""S3 storage helpers for generated conversation media."""

import logging
from dataclasses import dataclass
from datetime import datetime, timezone
from uuid import uuid4

import boto3

from src.common.s3 import delete_prefix
from src.config import settings

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class StoredImage:
    body: bytes
    content_type: str


class ConversationMediaStorage:
    """Store and sign generated media in the private conversation media bucket."""

    def __init__(self):
        self.bucket = settings.conversation_media_bucket
        self.client = boto3.client("s3", region_name=settings.conversation_media_region)

    def build_image_key(
        self,
        *,
        agent_id: str,
        conversation_id: str,
        message_id: str,
        extension: str,
    ) -> str:
        timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        safe_extension = extension.lower().lstrip(".") or "png"
        image_suffix = str(uuid4())
        return (
            f"agents/{agent_id}/conversations/{conversation_id}/"
            f"messages/{message_id}/{timestamp}_{image_suffix}.{safe_extension}"
        )

    def build_upload_key(self, *, agent_id: str, conversation_id: str, image_id: str, extension: str) -> str:
        """Where a user's uploaded image lives: under the conversation, so deleting it deletes the upload."""
        return f"agents/{agent_id}/conversations/{conversation_id}/uploads/{image_id}.{extension.lower().lstrip('.')}"

    def put_image(
        self,
        *,
        key: str,
        body: bytes,
        content_type: str,
        tagging: str | None = None,
    ) -> None:
        extra = {"Tagging": tagging} if tagging else {}
        self.client.put_object(
            Bucket=self.bucket,
            Key=key,
            Body=body,
            ContentType=content_type,
            **extra,
        )

    def retag(self, key: str, tags: dict[str, str]) -> None:
        self.client.put_object_tagging(
            Bucket=self.bucket,
            Key=key,
            Tagging={"TagSet": [{"Key": name, "Value": value} for name, value in tags.items()]},
        )

    def presign_get_url(self, key: str) -> str:
        return str(
            self.client.generate_presigned_url(
                "get_object",
                Params={"Bucket": self.bucket, "Key": key},
                ExpiresIn=settings.conversation_media_presign_ttl_seconds,
            )
        )

    def copy(self, source_key: str, target_key: str) -> None:
        """A copy without the source's tags, so it leaves any pending-upload lifecycle rule behind."""
        self.client.copy_object(
            Bucket=self.bucket,
            Key=target_key,
            CopySource={"Bucket": self.bucket, "Key": source_key},
            TaggingDirective="REPLACE",
        )

    def delete(self, key: str) -> None:
        self.client.delete_object(Bucket=self.bucket, Key=key)

    def presign_download_url(self, key: str, *, filename: str, content_type: str) -> str:
        """A link that downloads the file, never shows it inline: what it holds came from a stranger."""
        return str(
            self.client.generate_presigned_url(
                "get_object",
                Params={
                    "Bucket": self.bucket,
                    "Key": key,
                    "ResponseContentDisposition": f'attachment; filename="{filename}"',
                    "ResponseContentType": content_type,
                },
                ExpiresIn=settings.conversation_media_presign_ttl_seconds,
            )
        )

    def get_image(self, key: str) -> StoredImage:
        response = self.client.get_object(Bucket=self.bucket, Key=key)
        content_type = response.get("ContentType") or "application/octet-stream"
        body = response["Body"].read()
        return StoredImage(body=body, content_type=str(content_type))

    def delete_agent_prefix(self, agent_id: str) -> int:
        return self.delete_prefix(f"agents/{agent_id}/")

    def delete_conversation_prefix(self, agent_id: str, conversation_id: str) -> int:
        return self.delete_prefix(f"agents/{agent_id}/conversations/{conversation_id}/")

    def delete_object(self, key: str) -> None:
        self.client.delete_object(Bucket=self.bucket, Key=key)

    def delete_prefix(self, prefix: str) -> int:
        deleted = delete_prefix(self.client, self.bucket, prefix)
        if deleted:
            log.info("Deleted %d conversation media objects under %s", deleted, prefix)
        return deleted
