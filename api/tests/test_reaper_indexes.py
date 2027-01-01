"""The reapers find unfinished work through an index, not a table scan.

Crawl jobs, dream runs and documents in flight carry sparse `gsi2` keys only
while unfinished. Chat turns, tool jobs and unsent documents use a work-queue
marker (`src/common/work_queue.py`), because their `gsi2` is already spent
(get-by-id, or the in-flight partition). These tests pin the raw index state on
every transition, since a missed removal leaves a row in the reaper's partition
forever and a missed write makes it invisible.
"""

from __future__ import annotations

import importlib.util
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

from src.agents.models import Agent
from src.agents.repository import AgentRepository
from src.agents.tool_runtime.jobs.models import ToolJob, ToolJobStatus
from src.agents.tool_runtime.jobs.repository import TOOL_JOB_QUEUE, ToolJobRepository
from src.agents.turns.models import ConversationTurn, ConversationTurnStatus
from src.agents.turns.repository import TURN_QUEUE, ConversationTurnRepository
from src.common import work_queue
from src.documents.models import Document, DocumentStatus, OwnerKind
from src.documents.repository import DocumentRepository, unsent_queue
from src.dream.models import DreamRun, DreamRunStatus
from src.dream.repository import DreamRepository
from src.knowledge.models import CrawlConfig, CrawlJob, CrawlJobStatus
from src.knowledge.repository import CrawlJobRepository
from tests.mock_data import account_for, agent_fields, user_id_for

OWNER = "owner@example.com"
NOW = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)


def _raw(table, pk: str, sk: str) -> dict:
    return table.get_item(Key={"pk": pk, "sk": sk}).get("Item") or {}


def _markers(table, queue: str) -> list[dict]:
    return work_queue.list_markers(table, queue)


# -- crawl jobs: sparse gsi2 on the item -------------------------------------


def _crawl_job(status: CrawlJobStatus) -> CrawlJob:
    return CrawlJob(
        kb_id="kb-1", status=status, created_by=OWNER,
        config=CrawlConfig(source_url="https://example.com"),
        last_heartbeat_at=NOW - timedelta(hours=1),
    )


def test_crawl_job_is_indexed_only_while_in_progress(dynamodb_table):
    repository = CrawlJobRepository()
    pending, running, done = (
        _crawl_job(CrawlJobStatus.PENDING),
        _crawl_job(CrawlJobStatus.IN_PROGRESS),
        _crawl_job(CrawlJobStatus.COMPLETED),
    )
    for job in (pending, running, done):
        repository.save(job)

    assert "gsi2_pk" not in _raw(repository.table, pending.pk, pending.sk)
    assert _raw(repository.table, running.pk, running.sk)["gsi2_pk"] == "CrawlJobInProgress"
    assert "gsi2_pk" not in _raw(repository.table, done.pk, done.sk)
    assert [job.job_id for job in repository.find_in_progress()] == [running.job_id]

    # Finishing through a full save drops the index keys with the status.
    running.status = CrawlJobStatus.COMPLETED
    repository.save(running)
    assert "gsi2_pk" not in _raw(repository.table, running.pk, running.sk)
    assert repository.find_in_progress() == []


def test_crawl_cancel_and_reaper_fail_remove_the_index_keys(dynamodb_table):
    repository = CrawlJobRepository()
    cancelled, reaped = _crawl_job(CrawlJobStatus.IN_PROGRESS), _crawl_job(CrawlJobStatus.IN_PROGRESS)
    repository.save(cancelled)
    repository.save(reaped)

    assert repository.cancel_if_active(cancelled.job_id, cancelled.kb_id)
    assert repository.mark_failed_if_heartbeat_unchanged(
        reaped, failed_at=NOW, error_message="stale"
    )

    for job in (cancelled, reaped):
        assert "gsi2_pk" not in _raw(repository.table, job.pk, job.sk)
    assert repository.find_in_progress() == []


def test_crawl_heartbeat_indexes_a_job_written_before_the_index(dynamodb_table):
    repository = CrawlJobRepository()
    legacy = _crawl_job(CrawlJobStatus.IN_PROGRESS)
    item = legacy.to_dynamo_item()
    item.pop("gsi2_pk"), item.pop("gsi2_sk")
    repository.table.put_item(Item=item)
    assert repository.find_in_progress() == []

    assert repository.update_heartbeat(legacy.job_id, legacy.kb_id, NOW, {})

    assert [job.job_id for job in repository.find_in_progress()] == [legacy.job_id]


# -- dream runs: sparse gsi2 on the item -------------------------------------


def _dream_run(status: DreamRunStatus = DreamRunStatus.RUNNING) -> DreamRun:
    return DreamRun(
        run_id=f"run-{status.value}", agent_id="agent-1", user_id="user-1",
        owner_email=OWNER, status=status, started_at=NOW - timedelta(hours=1),
    )


def test_dream_reaper_fails_a_run_whose_lease_is_gone_and_deindexes_it(dynamodb_table):
    repository = DreamRepository()
    run = _dream_run()
    repository.save_run(run)
    assert _raw(repository.table, run.pk, run.sk)["gsi2_pk"] == "DreamRunRunning"

    assert repository.fail_stale_runs() == 1

    saved = _raw(repository.table, run.pk, run.sk)
    assert saved["status"] == DreamRunStatus.FAILED.value
    assert "gsi2_pk" not in saved
    assert repository.fail_stale_runs() == 0


def test_dream_reaper_leaves_a_run_holding_its_lease_indexed(dynamodb_table):
    repository = DreamRepository()
    run = _dream_run()
    repository.save_run(run)
    assert repository.try_acquire_run_lease(run.agent_id, run.user_id, run.run_id, 900)

    assert repository.fail_stale_runs() == 0
    assert _raw(repository.table, run.pk, run.sk)["gsi2_pk"] == "DreamRunRunning"

    run.status = DreamRunStatus.SUCCEEDED
    repository.save_run(run)
    assert "gsi2_pk" not in _raw(repository.table, run.pk, run.sk)


# -- documents: sparse gsi2 in flight, marker while unsent --------------------


def _document(**overrides) -> Document:
    fields = {
        "account_id": "account-1", "owner_kind": OwnerKind.CONVERSATION,
        "owner_id": "conv-1", "filename": "notes.txt", "attached_at": 0,
        "created_at": NOW - timedelta(days=2), "updated_at": NOW,
    }
    return Document(**{**fields, **overrides})


def test_document_is_indexed_in_flight_and_marked_unsent_at_once(dynamodb_table):
    repository = DocumentRepository()
    document = _document()
    repository.save(document)

    assert _raw(repository.table, document.pk, document.sk)["gsi2_pk"] == "DocumentInFlight"
    assert [d.document_id for d in repository.in_flight()] == [document.document_id]
    assert [d.document_id for d in repository.unsent(OwnerKind.CONVERSATION)] == [document.document_id]
    assert repository.unsent(OwnerKind.KNOWLEDGE_BASE) == []

    # Sent with a message: the marker goes, the in-flight index stays.
    repository.mark_attached(document, now=int(NOW.timestamp()))
    assert repository.unsent(OwnerKind.CONVERSATION) == []
    assert [d.document_id for d in repository.in_flight()] == [document.document_id]

    # A worker finishing it takes it out of the reaper's index in the same update.
    ready = document.model_copy(update={"status": DocumentStatus.READY, "updated_at": NOW})
    assert repository.save_in_flight(ready) is not None
    assert "gsi2_pk" not in _raw(repository.table, document.pk, document.sk)
    assert repository.in_flight() == []


def test_document_delete_removes_the_unsent_marker(dynamodb_table):
    repository = DocumentRepository()
    document = _document()
    repository.save(document)

    repository.delete(document)

    assert _markers(repository.table, unsent_queue(OwnerKind.CONVERSATION)) == []
    assert repository.unsent(OwnerKind.CONVERSATION) == []


def test_deleting_unsent_document_keeps_its_marker_for_the_sweep_to_retry(dynamodb_table):
    repository = DocumentRepository()
    document = _document(status=DocumentStatus.DELETING)
    repository.save(document)

    assert [d.document_id for d in repository.unsent(OwnerKind.CONVERSATION)] == [document.document_id]
    assert repository.in_flight() == []


def test_unsent_orphan_marker_is_cleaned_up(dynamodb_table):
    repository = DocumentRepository()
    work_queue.put_marker(
        repository.table, unsent_queue(OwnerKind.CONVERSATION), "gone",
        target_pk="DocumentOwner#conversation#conv-1", target_sk="Document#gone",
        queued_at=NOW.isoformat(),
    )

    assert repository.unsent(OwnerKind.CONVERSATION) == []
    assert _markers(repository.table, unsent_queue(OwnerKind.CONVERSATION)) == []


# -- chat turns and tool jobs: work-queue markers -----------------------------


def _turn(status: ConversationTurnStatus = ConversationTurnStatus.RUNNING) -> ConversationTurn:
    return ConversationTurn(
        conversation_id="conv-1", agent_id="agent-1", created_by=OWNER,
        status=status, created_at=NOW, started_at=NOW,
        last_heartbeat_at=NOW - timedelta(hours=1),
    )


def test_turn_marker_lives_only_while_running(dynamodb_table):
    repository = ConversationTurnRepository()
    turn = _turn()
    repository.create(turn)
    assert [m["marker_id"] for m in _markers(repository.table, TURN_QUEUE)] == [turn.turn_id]
    # Get-by-id still works while running: the marker, not the turn, is in the queue.
    assert repository.find_by_id(turn.turn_id) is not None

    repository.finish(turn, ConversationTurnStatus.SUCCEEDED)
    assert _markers(repository.table, TURN_QUEUE) == []
    assert repository.fail_stale_turns(now=NOW) == 0


def test_turn_reaper_deletes_the_marker_and_orphans(dynamodb_table):
    repository = ConversationTurnRepository()
    stale = _turn()
    repository.create(stale)
    work_queue.put_marker(
        repository.table, TURN_QUEUE, "gone",
        target_pk="CONVERSATION#conv-1", target_sk="TURN#gone",
        queued_at=NOW.isoformat(),
    )

    assert repository.fail_stale_turns(now=NOW) == 1
    assert _markers(repository.table, TURN_QUEUE) == []


def _tool_job(status: ToolJobStatus = ToolJobStatus.QUEUED) -> ToolJob:
    return ToolJob(
        account_id=account_for(OWNER), owner_id=user_id_for(OWNER),
        actor_email=OWNER, actor_id=OWNER, tool_name="execute_skill_action",
        skill_id="some_skill", action="do_the_thing", status=status,
        created_at=NOW - timedelta(hours=1),
    )


def test_tool_job_marker_lives_only_while_unfinished(dynamodb_table):
    repository = ToolJobRepository()
    job = _tool_job()
    repository.create(job)
    assert [m["marker_id"] for m in _markers(repository.table, TOOL_JOB_QUEUE)] == [job.job_id]

    repository.mark_running(job.job_id)
    assert [m["marker_id"] for m in _markers(repository.table, TOOL_JOB_QUEUE)] == [job.job_id]
    assert repository.find_by_id(job.job_id) is not None

    repository.mark_succeeded(job.job_id, {"ok": True})
    assert _markers(repository.table, TOOL_JOB_QUEUE) == []
    assert repository.fail_stale_jobs(now=NOW) == 0


def test_tool_job_reaper_deletes_the_marker_and_orphans(dynamodb_table):
    repository = ToolJobRepository()
    stale = _tool_job(ToolJobStatus.RUNNING)
    stale.started_at = NOW - timedelta(hours=1)
    repository.create(stale)
    work_queue.put_marker(
        repository.table, TOOL_JOB_QUEUE, "gone",
        target_pk=stale.pk, target_sk="ToolJob#gone", queued_at=NOW.isoformat(),
    )

    assert repository.fail_stale_jobs(now=NOW) == 1
    assert _markers(repository.table, TOOL_JOB_QUEUE) == []


# -- the one-off backfill for rows written before the index -------------------


def _backfill_module():
    path = Path(__file__).resolve().parent.parent / "scripts" / "backfill_reaper_indexes.py"
    spec = importlib.util.spec_from_file_location("backfill_reaper_indexes", path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def test_backfill_indexes_legacy_unfinished_rows_once(dynamodb_table):
    table = dynamodb_table
    legacy_crawl = _crawl_job(CrawlJobStatus.IN_PROGRESS).to_dynamo_item()
    legacy_turn = _turn().to_dynamo_item()
    legacy_document = _document().to_dynamo_item()
    for item in (legacy_crawl, legacy_turn, legacy_document):
        item.pop("gsi2_pk", None), item.pop("gsi2_sk", None)
        table.put_item(Item=item)
    # Enabled for A2A before discovery used markers
    agent = Agent(
        agent_name="Legacy", agent_architecture="krishna-memgpt", agent_provider="Bedrock", agent_persona="p",
        is_agent2agent_enabled=True, **agent_fields(OWNER),
    )
    table.put_item(Item=agent.to_dynamo_item())
    # Production still holds agents' rows from before accounts, beside their current ones: never index those.
    leftover = {key: value for key, value in agent.to_dynamo_item().items() if key not in ("account_id", "owner_id")}
    table.put_item(Item={**leftover, "pk": f"User#{OWNER}"})
    # A finished row is not the reaper's business.
    table.put_item(Item=_crawl_job(CrawlJobStatus.COMPLETED).to_dynamo_item())

    backfill = _backfill_module()
    counts = backfill.backfill(table, apply=False)
    assert counts == {"CrawlJob index": 1, "ConversationTurn marker": 1,
                      "Document index": 1, "Document marker": 1, "Agent marker": 1}
    assert CrawlJobRepository().find_in_progress() == []  # dry run wrote nothing

    backfill.backfill(table, apply=True)
    assert [j.job_id for j in CrawlJobRepository().find_in_progress()] == [legacy_crawl["job_id"]]
    assert ConversationTurnRepository().fail_stale_turns(now=NOW) == 1
    documents = DocumentRepository()
    assert [d.document_id for d in documents.in_flight()] == [legacy_document["document_id"]]
    assert [d.document_id for d in documents.unsent(OwnerKind.CONVERSATION)] == [legacy_document["document_id"]]

    assert [a.agent_id for a in AgentRepository().list_agent2agent_enabled().items] == [agent.agent_id]

    assert backfill.backfill(table, apply=True) == {}  # a re-run is a no-op
