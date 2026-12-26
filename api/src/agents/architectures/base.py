"""
Base Agent Architecture interface.

Agent architectures are responsible for the end-to-end workflow of handling
a user message, including:
- Building context (conversation history, memory blocks, tools, etc.)
- Calling the LLM provider
- Deciding whether to loop or return the response
- Emitting SSE events throughout the lifecycle
"""

import logging
from abc import ABC, abstractmethod
from typing import AsyncIterator

from pydantic import BaseModel, Field

from src.agents.turn_request import TurnRequest
from src.exceptions import client_error_message
from src.skills.models import ActorKind
from src.llm.events import SSEEvent, SSEEventType

log = logging.getLogger(__name__)


def turn_error_message(exc: Exception, actor_kind: ActorKind) -> str:
    """The owner sees what went wrong with their own agent (a provider rejecting their key, say).
    Everyone else sees only that it failed, unless the error was written for them."""
    return str(exc) if actor_kind == ActorKind.OWNER else client_error_message(exc)


class AgentInvocationResult(BaseModel):
    """Buffered result for non-streaming agent invocation."""

    events: list[SSEEvent] = Field(default_factory=list)
    response_text: str = ""
    user_message_id: str | None = None
    assistant_message_id: str | None = None
    success: bool = True
    error: str | None = None

    def add(self, event: SSEEvent) -> None:
        """Fold one streamed event into the buffered result."""
        self.events.append(event)

        if event.event_type == SSEEventType.AGENT_RESPONSE_TO_USER:
            self.response_text += event.content
        elif event.event_type == SSEEventType.USER_MESSAGE_SAVED:
            self.user_message_id = event.message_id
        elif event.event_type == SSEEventType.ASSISTANT_MESSAGE_SAVED:
            self.assistant_message_id = event.message_id
        elif event.event_type == SSEEventType.ERROR:
            self.success = False
            self.error = event.content


class AgentArchitecture(ABC):
    """
    Abstract base class for agent architectures.

    Each architecture implements a different approach to handling conversations:
    - krishna-mini: Simple conversation with fixed context window
    - krishna-memgpt: Memory-augmented architecture with working memory, reflection, etc.
    """

    async def handle_message(self, request: TurnRequest) -> AsyncIterator[SSEEvent]:
        """
        Handle a user message and stream SSE events.

        Runs `_run_turn` and owns the two things every architecture must get
        right identically: any escaping exception becomes a single ERROR event,
        and a turn that did not fail ends with STREAM_COMPLETE.
        """
        failed = False
        try:
            async for event in self._run_turn(request):
                failed = failed or event.event_type == SSEEventType.ERROR
                yield event
        except Exception as exc:
            log.error("Error in %s turn: %s", self.name, exc, exc_info=True)
            yield SSEEvent(event_type=SSEEventType.ERROR, content=turn_error_message(exc, request.actor_kind))
            return

        if not failed:
            yield SSEEvent(event_type=SSEEventType.STREAM_COMPLETE, content="Response complete")

    def _run_turn(self, request: TurnRequest) -> AsyncIterator[SSEEvent]:
        """Stream one turn's content events. Errors may simply be raised.

        Not abstract: a test double is free to override `handle_message`
        directly when it wants no lifecycle handling at all.
        """
        raise NotImplementedError(f"{type(self).__name__} must implement _run_turn")

    async def handle_message_buffered(self, request: TurnRequest) -> AgentInvocationResult:
        """
        Handle a user message and return a buffered invocation result.

        This is intended for non-streaming callers such as automations. The default
        implementation consumes the streaming contract and preserves the full event
        timeline while extracting commonly needed message IDs and response text.
        """
        result = AgentInvocationResult()

        async for event in self.handle_message(request):
            result.add(event)

        return result

    @property
    @abstractmethod
    def name(self) -> str:
        """Return the architecture name (e.g., 'krishna-mini')."""
        pass

    def __repr__(self) -> str:
        return f"{self.__class__.__name__}(name={self.name})"
