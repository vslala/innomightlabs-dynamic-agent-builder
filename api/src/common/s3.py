"""S3 operations more than one storage needs."""

from typing import Any


def delete_prefix(client: Any, bucket: str, prefix: str) -> int:
    """Delete every object under the prefix and say how many. S3 reports objects it refused to delete in its
    response rather than raising, so that is raised here: a caller must not take them for gone."""
    deleted = 0
    for page in client.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
        objects = [{"Key": obj["Key"]} for obj in page.get("Contents", [])]
        if not objects:
            continue
        response = client.delete_objects(Bucket=bucket, Delete={"Objects": objects, "Quiet": True}) or {}
        if errors := response.get("Errors"):
            raise OSError(f"S3 refused to delete {len(errors)} object(s) under {prefix}: {errors[0].get('Code')}")
        deleted += len(objects)
    return deleted
