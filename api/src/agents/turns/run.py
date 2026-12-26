"""Detached execution of one chat turn.

`start_turn` hands the turn to `asyncio.create_task` and returns immediately.
The task is not part of the HTTP request's task tree, so a client disconnect
cannot reach it — see api/docs/LLD-async-chat-turns.md ("3. Driving the turn").
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass, replace
from datetime import datetime, timezone
from typing import TYPE_CHECKING, Callable, Protocol

from src.agents.architectures import get_agent_architecture
from src.agents.architectures.base import AgentArchitecture, turn_error_message
from src.agents.turn_request import TurnRequest
from src.agents.turns.models import ConversationTurn, ConversationTurnStatus
from src.agents.turns.repository import ConversationTurnRepository
from src.agents.turns.transcript import TurnTranscript
from src.config import settings
from src.conversations.repository import ConversationRepository
from src.llm.events import SSEEvent, SSEEventType

if TYPE_CHECKING:
    from src.agents.agentic_loop import TurnResume
    from src.conversations.models import Conversation

log = logging.getLogger(__name__)

_STOPPED_BY_USER = "Stopped by the user"


@dataclass(frozen=True)
class RunningTurn:
    """A turn this process is running: its row, its replayable events, and the task driving it."""

    turn: ConversationTurn
    transcript: TurnTranscript
    task: "asyncio.Task[None]"


#: Turns started here, kept for the transcript grace window after they finish so a client can reattach.
_running: dict[str, RunningTurn] = {}


@dataclass(frozen=True)
class TurnInput:
    """What a turn starts from: the user's message, and a paused turn to carry on, if it is one."""

    user_message: str
    resume: "TurnResume | None" = None


class TurnPrelude(Protocol):
    """The platform's part of a turn, done before the agent's: running what the person just approved."""

    async def run(self, emit: Callable[[SSEEvent], None]) -> TurnInput:
        """Emit what it does as the turn's own events; return what the agent's part starts from."""
        ...


def start_turn(
    request: TurnRequest,
    *,
    #: Runs the turn instead of the agent's own architecture, for agents that aren't in the factory (Ila)
    architecture: AgentArchitecture | None = None,
    #: Runs first and decides the user message (a consent decision); the request's `user_message` is then unused
    prelude: TurnPrelude | None = None,
) -> RunningTurn:
    now = datetime.now(timezone.utc)
    turn = ConversationTurn(
        conversation_id=request.conversation.conversation_id,
        agent_id=request.agent.agent_id,
        created_by=request.owner_email,
        created_at=now,
        started_at=now,
        last_heartbeat_at=now,
    )
    ConversationTurnRepository().create(turn)

    transcript = TurnTranscript(turn_id=turn.turn_id)
    task = asyncio.create_task(
        _drive_turn(turn=turn, transcript=transcript, request=request, architecture=architecture, prelude=prelude)
    )
    # The task cannot run before this returns (no await in between), so it is registered before it starts.
    running = _running[turn.turn_id] = RunningTurn(turn=turn, transcript=transcript, task=task)
    return running


def live_transcript(turn_id: str) -> TurnTranscript | None:
    """The replayable events of a turn this process ran recently, for a client reattaching to it."""
    running = _running.get(turn_id)
    return running.transcript if running else None


def stop_turn(turn: ConversationTurn) -> None:
    """Cancel a live turn's task, or mark it cancelled if its process is gone."""
    running = _running.get(turn.turn_id)
    if running and not running.task.done():
        running.task.cancel()
        return
    ConversationTurnRepository().finish(
        turn, ConversationTurnStatus.CANCELLED, error=_STOPPED_BY_USER
    )


async def _drive_turn(
    *,
    turn: ConversationTurn,
    transcript: TurnTranscript,
    request: TurnRequest,
    architecture: AgentArchitecture | None,
    prelude: TurnPrelude | None,
) -> None:
    turn_repo = ConversationTurnRepository()
    heartbeat_task = asyncio.create_task(_keep_heartbeat(turn, turn_repo))
    failed_error: str | None = None

    try:
        architecture = architecture or get_agent_architecture(request.agent.agent_architecture)
        if prelude:
            turn_input = await prelude.run(transcript.record)
            request = replace(request, user_message=turn_input.user_message, resume=turn_input.resume)
        async for event in architecture.handle_message(request):  # pyright: ignore[reportGeneralTypeIssues]
            transcript.record(event)
            if event.event_type == SSEEventType.USER_MESSAGE_SAVED:
                turn.user_message_id = event.message_id
            elif event.event_type == SSEEventType.ASSISTANT_MESSAGE_SAVED:
                turn.assistant_message_id = event.message_id
            elif event.event_type == SSEEventType.ERROR:
                failed_error = event.content

        turn_repo.finish(
            turn,
            ConversationTurnStatus.FAILED if failed_error else ConversationTurnStatus.SUCCEEDED,
            error=failed_error,
            assistant_message_id=turn.assistant_message_id,
        )
    except asyncio.CancelledError:
        turn_repo.finish(turn, ConversationTurnStatus.CANCELLED, error=_STOPPED_BY_USER)
        raise
    except Exception as exc:
        log.error("Chat turn %s failed: %s", turn.turn_id, exc, exc_info=True)
        transcript.record(SSEEvent(event_type=SSEEventType.ERROR, content=turn_error_message(exc, request.actor_kind)))
        turn_repo.finish(turn, ConversationTurnStatus.FAILED, error=str(exc))
    finally:
        # The user sent a message either way, so the conversation counts as
        # active on every outcome -- including the ones that used to skip this.
        _touch_conversation(request.conversation)
        heartbeat_task.cancel()
        transcript.finish()
        asyncio.get_running_loop().call_later(
            settings.chat_turn_transcript_grace_seconds, _running.pop, turn.turn_id, None
        )


def _touch_conversation(conversation: "Conversation") -> None:
    """Best-effort: a failed sidebar timestamp must not fail the turn."""
    try:
        ConversationRepository().touch(conversation)
    except Exception:
        log.warning(
            "Failed to bump updated_at for conversation %s",
            conversation.conversation_id,
            exc_info=True,
        )


async def _keep_heartbeat(turn: ConversationTurn, turn_repo: ConversationTurnRepository) -> None:
    """A plain liveness ticker — deliberately not tied to LLM/tool activity.

    There is no wall-clock budget on a turn. What must be detected is "no task
    is processing this record any more", not "the LLM is slow"; an
    event-driven heartbeat would stop beating during a legitimate long tool
    call and the reaper would kill a live turn.
    """
    while True:
        await asyncio.sleep(settings.chat_turn_heartbeat_interval_seconds)
        turn_repo.heartbeat(turn)
