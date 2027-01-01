#!/usr/bin/env python3
"""
Indexes the work that was already unfinished when the reapers stopped scanning.

The stale-job reapers used to scan the whole table every five minutes. They now
query a sparse gsi2 partition (crawl jobs, dream runs, documents in flight) or a
work-queue marker (chat turns, tool jobs, unsent documents) — see
`src/common/work_queue.py`. Rows written before that change carry neither, so a
job whose worker died before the deploy would never be reaped. Likewise, agents
already enabled for A2A have no marker, so public discovery wouldn't list them.
This one-off scan writes the index keys / markers those rows would have had.

Running it again is safe: rows already indexed are left alone.

Usage:
    uv run python scripts/backfill_reaper_indexes.py           # dry run: says what it would write
    uv run python scripts/backfill_reaper_indexes.py --apply   # write the index keys and markers

Run it once, after deploying the reaper change. Uses the API's own settings
(DYNAMODB_TABLE, DYNAMODB_ENDPOINT, AWS credentials). Against production, run it
through `railway run` so they come from the service, never from a file.
"""

from __future__ import annotations

import argparse
import sys
from collections import Counter
from collections.abc import Iterator
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from boto3.dynamodb.conditions import Attr  # noqa: E402

from src.agents.repository import A2A_DIRECTORY  # noqa: E402
from src.agents.tool_runtime.jobs.repository import TOOL_JOB_QUEUE  # noqa: E402
from src.agents.turns.repository import TURN_QUEUE  # noqa: E402
from src.common import work_queue  # noqa: E402
from src.config import settings  # noqa: E402
from src.db import get_dynamodb_resource  # noqa: E402
from src.documents.models import DOCUMENT_IN_FLIGHT_INDEX_PK, IN_FLIGHT, OwnerKind  # noqa: E402
from src.documents.repository import unsent_queue  # noqa: E402
from src.dream.models import DREAM_RUN_RUNNING_INDEX_PK  # noqa: E402
from src.knowledge.models import CRAWL_JOB_IN_PROGRESS_INDEX_PK  # noqa: E402

#: entity_type -> (statuses the reaper looks for, gsi2 partition they belong in).
#: Chat turns and tool jobs are markers instead; their gsi2 is get-by-id.
SPARSE_INDEXES = {
    "CrawlJob": ({"in_progress"}, CRAWL_JOB_IN_PROGRESS_INDEX_PK),
    "DreamRun": ({"running"}, DREAM_RUN_RUNNING_INDEX_PK),
    "Document": ({status.value for status in IN_FLIGHT}, DOCUMENT_IN_FLIGHT_INDEX_PK),
}
MARKER_QUEUES = {
    "ConversationTurn": ({"running"}, TURN_QUEUE, "turn_id"),
    "ToolJob": ({"queued", "running"}, TOOL_JOB_QUEUE, "job_id"),
}
ENTITY_TYPES = [*SPARSE_INDEXES, *MARKER_QUEUES, "Agent"]


def unfinished_items(table: Any) -> Iterator[dict[str, Any]]:
    """Every row a reaper looks for. A one-off script, so a scan is fine — it is
    the scan the reapers themselves no longer do every five minutes."""
    kwargs: dict[str, Any] = {"FilterExpression": Attr("entity_type").is_in(ENTITY_TYPES)}
    while True:
        response = table.scan(**kwargs)
        yield from response.get("Items", [])
        if "LastEvaluatedKey" not in response:
            return
        kwargs["ExclusiveStartKey"] = response["LastEvaluatedKey"]


def writes_for(item: dict[str, Any]) -> list[tuple[str, dict[str, Any]]]:
    """What this row is missing: ("index", {...}) to set its gsi2 keys, or
    ("marker", item) to put its work-queue marker. Empty when already indexed."""
    entity_type, status = item.get("entity_type"), item.get("status")
    writes: list[tuple[str, dict[str, Any]]] = []
    if entity_type in SPARSE_INDEXES:
        statuses, index_pk = SPARSE_INDEXES[entity_type]
        if status in statuses and item.get("gsi2_pk") != index_pk:
            writes.append(("index", {"gsi2_pk": index_pk, "gsi2_sk": _index_sk(item)}))
    if entity_type in MARKER_QUEUES:
        statuses, queue, id_field = MARKER_QUEUES[entity_type]
        if status in statuses:
            writes.append(("marker", work_queue.marker_item(
                queue, item[id_field],
                target_pk=item["pk"], target_sk=item["sk"],
                queued_at=str(item.get("created_at") or ""),
                ttl=int(item["ttl"]) if item.get("ttl") else None,
            )))
    if entity_type == "Document" and item.get("attached_at") == 0:
        writes.append(("marker", work_queue.marker_item(
            unsent_queue(OwnerKind(item["owner_kind"])), item["document_id"],
            target_pk=item["pk"], target_sk=item["sk"],
            queued_at=str(item.get("created_at") or ""),
        )))
    # Only the account's row is the agent: rows under User# are leftovers from before accounts, and can't be read.
    if entity_type == "Agent" and item.get("is_agent2agent_enabled") and item["pk"].startswith("Account#"):
        writes.append(("marker", work_queue.marker_item(
            A2A_DIRECTORY, item["agent_id"],
            target_pk=item["pk"], target_sk=item["sk"],
            queued_at=str(item.get("created_at") or ""),
        )))
    return writes


def _index_sk(item: dict[str, Any]) -> str:
    # Matches each model's to_dynamo_item: the row's own sk, except dream runs,
    # whose sk carries started_at and whose index sk is the run id alone.
    if item["entity_type"] == "DreamRun":
        return f"DreamRun#{item['run_id']}"
    return str(item["sk"])


def backfill(table: Any, *, apply: bool) -> Counter[str]:
    counts: Counter[str] = Counter()
    for item in unfinished_items(table):
        for kind, payload in writes_for(item):
            if kind == "marker" and "Item" in table.get_item(
                Key={"pk": payload["pk"], "sk": payload["sk"]}
            ):
                continue  # already indexed; a re-run leaves it alone
            counts[f"{item['entity_type']} {kind}"] += 1
            if not apply:
                continue
            if kind == "index":
                table.update_item(
                    Key={"pk": item["pk"], "sk": item["sk"]},
                    UpdateExpression="SET gsi2_pk = :pk, gsi2_sk = :sk",
                    ExpressionAttributeValues={":pk": payload["gsi2_pk"], ":sk": payload["gsi2_sk"]},
                )
            else:
                table.put_item(Item=payload)
    return counts


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--apply", action="store_true", help="write the index keys and markers (default: dry run)")
    args = parser.parse_args()

    table = get_dynamodb_resource().Table(settings.dynamodb_table)
    # Where this will read and write: a shell that exports a local DYNAMODB_ENDPOINT overrides what `railway run`
    # brings, and the first sign is a "table not found" or, worse, a write to the wrong table.
    print(f"table {settings.dynamodb_table} at {settings.dynamodb_endpoint or 'AWS ' + settings.aws_region}")
    counts = backfill(table, apply=args.apply)
    for label, count in sorted(counts.items()):
        print(f"{'wrote' if args.apply else 'would write'} {count} x {label}")
    if not counts:
        print("nothing to backfill: every unfinished row is already indexed")


if __name__ == "__main__":
    main()
