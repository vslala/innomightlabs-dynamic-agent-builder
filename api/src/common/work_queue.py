"""Work-queue markers: how a reaper finds unfinished work without scanning the table.

A marker is a small item that exists only while a piece of work is unfinished:

    pk = Work#{queue}#{marker_id}, sk = Work
    gsi2_pk = Work#{queue}, gsi2_sk = {queued_at}#{marker_id}
    target_pk / target_sk = the work item's own keys

The reaper queries `gsi2_pk = Work#{queue}`, then batch-gets the targets to check
their heartbeats, so its cost scales with in-flight work, not with the table.
(December 2026: five reapers scanning the whole table every five minutes read
375M units, $46.87, to find a handful of stale rows.)

A marker item, rather than sparse `gsi2` keys on the work item itself, because
some work items already spend their one `gsi2_pk` on get-by-id (chat turns, tool
jobs) and a document can be in flight and unsent at once. Where the item's
`gsi2` is free, the sparse keys go on the item instead (crawl jobs, dream runs,
documents in flight), following blueprints and automation run retention.
See docs/LLD-dynamodb-single-table-map.md, O7.

The same markers list anything else that is rare across accounts and would
otherwise need a scan: the A2A-enabled agents in public discovery.

Markers are maintained by the owning repository on every transition into and out
of the unfinished state. A marker whose target is gone or finished is an orphan
(a crash between the two writes); the reaper deletes those as it finds them, so
callers of `list_markers` should clean up after themselves.
"""

from __future__ import annotations

from typing import Any, Optional

from boto3.dynamodb.conditions import Key

#: DynamoDB's BatchGetItem takes at most this many keys.
BATCH_GET_LIMIT = 100


def marker_key(queue: str, marker_id: str) -> dict[str, str]:
    return {"pk": f"Work#{queue}#{marker_id}", "sk": "Work"}


def marker_item(
    queue: str,
    marker_id: str,
    *,
    target_pk: str,
    target_sk: str,
    queued_at: str,
    ttl: Optional[int] = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {
        **marker_key(queue, marker_id),
        "entity_type": "WorkMarker",
        "queue": queue,
        "marker_id": marker_id,
        "gsi2_pk": f"Work#{queue}",
        "gsi2_sk": f"{queued_at}#{marker_id}",
        "target_pk": target_pk,
        "target_sk": target_sk,
    }
    if ttl is not None:
        item["ttl"] = ttl
    return item


def put_marker(table: Any, queue: str, marker_id: str, **kwargs: Any) -> None:
    table.put_item(Item=marker_item(queue, marker_id, **kwargs))


def delete_marker(table: Any, queue: str, marker_id: str) -> None:
    table.delete_item(Key=marker_key(queue, marker_id))


def list_markers(table: Any, queue: str) -> list[dict[str, Any]]:
    """Every marker in the queue, oldest first."""
    query: dict[str, Any] = {
        "IndexName": "gsi2",
        "KeyConditionExpression": Key("gsi2_pk").eq(f"Work#{queue}"),
    }
    markers: list[dict[str, Any]] = []
    while True:
        response = table.query(**query)
        markers.extend(response.get("Items", []))
        if "LastEvaluatedKey" not in response:
            return markers
        query["ExclusiveStartKey"] = response["LastEvaluatedKey"]


def page_markers(
    table: Any, queue: str, *, limit: int, cursor: Optional[dict] = None
) -> tuple[list[dict[str, Any]], Optional[dict]]:
    """One page of the queue, oldest first, and the cursor for the next one."""
    query: dict[str, Any] = {
        "IndexName": "gsi2",
        "KeyConditionExpression": Key("gsi2_pk").eq(f"Work#{queue}"),
        "Limit": limit,
    }
    if cursor:
        query["ExclusiveStartKey"] = cursor
    response = table.query(**query)
    return response.get("Items", []), response.get("LastEvaluatedKey")


def get_targets(dynamodb: Any, table_name: str, markers: list[dict[str, Any]]) -> dict[tuple[str, str], dict[str, Any]]:
    """The markers' target items by (pk, sk); a missing key means the target is gone.

    Strongly consistent: there are only as many targets as there is in-flight
    work, and the reaper decides staleness from what it reads here.
    """
    keys = list(dict.fromkeys((marker["target_pk"], marker["target_sk"]) for marker in markers))
    found: dict[tuple[str, str], dict[str, Any]] = {}
    for start in range(0, len(keys), BATCH_GET_LIMIT):
        request: dict[str, Any] = {
            table_name: {
                "Keys": [{"pk": pk, "sk": sk} for pk, sk in keys[start : start + BATCH_GET_LIMIT]],
                "ConsistentRead": True,
            }
        }
        while request:
            response = dynamodb.batch_get_item(RequestItems=request)
            for item in response["Responses"].get(table_name, []):
                found[(item["pk"], item["sk"])] = item
            request = response.get("UnprocessedKeys") or {}
    return found
