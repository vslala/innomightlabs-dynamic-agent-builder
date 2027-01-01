"""The scheduler's background work is blocking boto3: on the event loop it stalls every request and chat stream."""

import asyncio
import threading

import pytest

from src.agents.tool_runtime.jobs.repository import ToolJobRepository
from src.agents.turns.repository import ConversationTurnRepository
from src.automations.triggers.lead_captured import LeadEventDispatcher
from src.blueprints import executor
from src.dream.repository import DreamRepository
from src.knowledge.run_state import CrawlJobStateService
from src.scheduler.repository import SchedulerRepository
from src.scheduler.runtime import SchedulerRuntime


@pytest.mark.parametrize(
    ("job", "owner", "method"),
    [
        ("_reap_stale_crawl_jobs", CrawlJobStateService, "fail_stale_jobs"),
        ("_reap_stale_dream_runs", DreamRepository, "fail_stale_runs"),
        ("_reap_stale_chat_turns", ConversationTurnRepository, "fail_stale_turns"),
        ("_reap_stale_tool_jobs", ToolJobRepository, "fail_stale_jobs"),
        ("_recover_blueprint_applies", executor, "recover_interrupted"),
    ],
)
async def test_a_reaper_runs_off_the_event_loop(dynamodb_table, monkeypatch, job, owner, method):
    threads = []

    def record(*args, **kwargs) -> int:
        threads.append(threading.current_thread())
        return 0

    monkeypatch.setattr(owner, method, record)

    await getattr(SchedulerRuntime(repository=SchedulerRepository()), job)()

    assert len(threads) == 1
    assert threads[0] is not threading.current_thread()


async def test_lead_events_are_read_off_the_loop_and_handled_on_it(dynamodb_table, monkeypatch):
    loop_thread = threading.current_thread()
    seen = {}

    def due(self, now=None):
        seen["read"] = threading.current_thread()
        return ["an event"]

    def dispatch(self, events, now=None) -> int:
        asyncio.get_running_loop()  # starting a run needs it
        seen["handled"] = (threading.current_thread(), events)
        return len(events)

    monkeypatch.setattr(LeadEventDispatcher, "due", due)
    monkeypatch.setattr(LeadEventDispatcher, "dispatch", dispatch)

    await SchedulerRuntime(repository=SchedulerRepository())._dispatch_lead_events()

    assert seen["read"] is not loop_thread
    assert seen["handled"] == (loop_thread, ["an event"])


async def test_a_failing_reaper_does_not_raise(dynamodb_table, monkeypatch):
    def broken(self) -> int:
        raise RuntimeError("DynamoDB is unavailable")

    monkeypatch.setattr(DreamRepository, "fail_stale_runs", broken)

    await SchedulerRuntime(repository=SchedulerRepository())._reap_stale_dream_runs()
