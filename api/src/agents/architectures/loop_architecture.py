"""The one turn driver every tool-loop architecture runs on.

The driver does what must happen the same way every turn: save the message, open the provider, run the agentic loop
and keep the reply. An architecture decides what the turn knows and may do, as a `TurnPlan`.
"""

from collections.abc import Callable
from dataclasses import dataclass
from typing import Any, AsyncIterator

from src.agents.agentic_loop import PromptRefreshNeeded, TurnComplete, TurnPaused, run_agentic_tool_loop
from src.agents.loop_context import replace_system_prompt
from src.agents.provider_session import open_provider_session
from src.agents.runtime_state import AgentTurnState
from src.agents.tool_audit import ToolCallAuditLog
from src.agents.tool_execution import ToolExecutionRouter
from src.agents.turn_outputs import TurnOutputs
from src.agents.turn_request import TurnRequest
from src.llm.conversation_strategy import FixedWindowStrategy, ReferenceTags
from src.llm.events import SSEEvent, SSEEventType
from src.llm.messages import ChatMessage
from src.messages.models import Message
from src.messages.repositories import MessageRepository, get_message_repository
from src.settings.repository import ProviderSettingsRepository, get_provider_settings_repository
from src.skills.models import ActorKind

from .base import AgentArchitecture


def _chosen_in_chat(request: TurnRequest) -> str | None:
    """The conversation's own reasoning effort. The agent's owner pays for it, so only their turns take it."""
    if request.actor_kind != ActorKind.OWNER:
        return None
    return request.conversation.reasoning_effort_for(request.agent.agent_provider, request.agent.agent_model)


@dataclass(frozen=True)
class TurnPlan:
    """What an architecture decided for one turn."""

    history: list[ChatMessage]
    system_prompt: str
    #: Renders the system prompt again, after a tool changed what it shows
    refresh_prompt: Callable[[], str]
    tools: list[dict[str, Any]]
    tool_router: ToolExecutionRouter
    #: What the chat shows while the first call is made
    notice: str = "Connecting to AI model..."


class LoopArchitecture(AgentArchitecture):
    def __init__(
        self,
        *,
        max_context_words: int,
        message_repository: MessageRepository | None = None,
        provider_settings_repository: ProviderSettingsRepository | None = None,
    ):
        self.message_repo = message_repository or get_message_repository("dynamodb")
        self.provider_settings_repo = provider_settings_repository or get_provider_settings_repository()
        self.conversation_strategy = FixedWindowStrategy(max_words=max_context_words)

    async def _drive(
        self,
        request: TurnRequest,
        state: AgentTurnState,
        plan: Callable[[list[Message]], TurnPlan],
    ) -> AsyncIterator[SSEEvent]:
        """Run one turn. `plan` is given every message in the conversation, the one just saved included."""
        conversation_id = state.conversation_id
        user_msg = Message(
            conversation_id=conversation_id,
            created_by=state.actor_email,
            role="user",
            content=request.user_message,
            attachments=request.attachments,
            image_attachments=request.images,
            references=request.references,
        )
        self.message_repo.save(user_msg)
        state.user_message_id = user_msg.message_id
        yield SSEEvent(
            event_type=SSEEventType.USER_MESSAGE_SAVED,
            content="User message saved",
            message_id=user_msg.message_id,
        )

        yield _notice("Loading provider configuration...")
        session = await open_provider_session(
            request.agent,
            provider_settings_repo=self.provider_settings_repo,
            reasoning_effort=_chosen_in_chat(request),
        )

        yield _notice("Building conversation context...")
        turn = plan(self.message_repo.find_by_conversation(conversation_id))
        context = [ChatMessage.of("system", turn.system_prompt), *turn.history]

        yield _notice(turn.notice)
        outputs = TurnOutputs()
        audit = ToolCallAuditLog(
            message_repo=self.message_repo,
            conversation_id=conversation_id,
            actor_email=state.actor_email,
        )
        async for item in run_agentic_tool_loop(
            provider=session.provider,
            context=context,
            credentials=session.credentials,
            tools=turn.tools,
            model=state.model_name,
            tool_router=turn.tool_router,
            state=state,
            resume_exchange=request.resume.exchange if request.resume else None,
        ):
            if isinstance(item, TurnComplete):
                outputs.full_text = item.full_text
                outputs.stop_reason = item.stop_reason
                continue
            if isinstance(item, TurnPaused):
                outputs.paused = item
                continue
            if isinstance(item, PromptRefreshNeeded):
                # A tool changed what the prompt shows, so the next call must not see the old one
                replace_system_prompt(context, turn.refresh_prompt())
                continue

            yield item
            for event in outputs.absorb(item):
                yield event
            audit.observe(item)
            if item.event_type == SSEEventType.ERROR:
                return

        for event in outputs.save_reply(
            self.message_repo,
            conversation_id=conversation_id,
            actor_email=state.actor_email,
            model_name=state.model_name,
        ):
            yield event

    def _history(
        self,
        request: TurnRequest,
        state: AgentTurnState,
        messages: list[Message],
        reference_tags: ReferenceTags | None = None,
    ) -> list[ChatMessage]:
        """The conversation window the model is shown."""
        if request.resume:
            # The paused reply and the person's decision are the card; the exchange carries the turn itself
            left_out = {request.resume.paused_reply_id, state.user_message_id}
            messages = [message for message in messages if message.message_id not in left_out]
        return self.conversation_strategy.build_context(
            messages,
            session_timeout_minutes=request.agent.session_timeout_minutes,
            reference_tags=reference_tags,
        )


def _notice(content: str) -> SSEEvent:
    return SSEEvent(event_type=SSEEventType.LIFECYCLE_NOTIFICATION, content=content)
