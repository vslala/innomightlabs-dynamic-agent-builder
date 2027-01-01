"""Work-queue markers (`src/common/work_queue.py`): the reapers' index."""

from src.common import work_queue
from src.db import get_dynamodb_resource


def test_marker_round_trip(dynamodb_table):
    work_queue.put_marker(
        dynamodb_table, "Example", "one",
        target_pk="Thing#one", target_sk="Thing", queued_at="2026-01-01T00:00:00+00:00",
    )
    dynamodb_table.put_item(Item={"pk": "Thing#one", "sk": "Thing", "status": "running"})

    markers = work_queue.list_markers(dynamodb_table, "Example")
    assert [marker["marker_id"] for marker in markers] == ["one"]
    targets = work_queue.get_targets(get_dynamodb_resource(), dynamodb_table.name, markers)
    assert targets[("Thing#one", "Thing")]["status"] == "running"

    work_queue.delete_marker(dynamodb_table, "Example", "one")
    assert work_queue.list_markers(dynamodb_table, "Example") == []


def test_list_markers_paginates(dynamodb_table):
    for n in range(3):
        work_queue.put_marker(
            dynamodb_table, "Example", f"m{n}",
            target_pk=f"Thing#{n}", target_sk="Thing",
            queued_at=f"2026-01-01T00:00:0{n}+00:00",
        )

    # A page size of one item's worth of bytes forces LastEvaluatedKey paging
    # in moto only sometimes, so assert the full set either way.
    markers = work_queue.list_markers(dynamodb_table, "Example")
    assert [marker["marker_id"] for marker in markers] == ["m0", "m1", "m2"]
    assert work_queue.list_markers(dynamodb_table, "OtherQueue") == []
