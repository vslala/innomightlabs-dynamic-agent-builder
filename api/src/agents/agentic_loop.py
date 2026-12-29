"""Agentic tool loop: LLM -> tool calls -> tool results -> LLM.

The loop streams `SSEEvent`s straight through, so the architecture consuming it
does not have to translate a parallel event vocabulary back into SSE. Two
control signals are not events and so have their own types: `PromptRefreshNeeded`
and `TurnComplete`.
"""

from __future__ import annotations

import asyncio
import copy
import json
import logging
import time
from dataclasses import dataclass, field, replace
from datetime import datetime, timezone
from enum import Enum, auto
from typing import Any, AsyncIterator, Optional, Protocol

from src.agents.async_jobs import extract_async_job_status
from src.agents.runtime_state import AgentTurnState
from src.agents.loop_context import (
    add_to_reply,
    append_assistant_reply,
    append_user_tool_results,
    drop_bound_reasoning,
    tool_result_block,
)
from src.agents.tool_display import derive_display_tool
from src.agents.tool_runtime import ToolExecutionOutcome
from src.agents.turn_runtime import AgentTurnRuntime, emit_turn_event, use_turn_runtime
from src.common import MAX_TOOL_ITERATIONS
from src.llm.events import SSEEvent, SSEEventType
from src.llm.chat import LLMEvent
from src.llm.messages import ChatMessage, ContentBlock, ReasoningBlock, TextBlock, ToolResultBlock
from src.token_usage.models import TokenUsageRecord
from src.token_usage.service import TokenUsageService

log = logging.getLogger(__name__)

#: How long the loop will wait, in total, for one async tool job to finish.
ASYNC_TOOL_MAX_IN_TURN_WAIT_SECONDS = 120 * 60
ASYNC_JOB_POLL_SECONDS = 2

POST_TOOL_CONTINUATION_PROMPT = (
    "Review the original user request and the latest tool result. "
    "If any requested work remains, call the next required tool now. "
    "Only provide a final answer when all requested work is complete. "
    "Do not say you will do something next unless you call the tool for it in this response."
)
FINAL_SUMMARY_PROMPT = (
    "Tool use is finished for this turn. Using only the tool results above, tell the user what was done, "
    "what was found, and anything that failed or still needs their input."
)
ITERATION_LIMIT_SUMMARY_PROMPT = (
    f"This turn has reached its limit of {MAX_TOOL_ITERATIONS} model calls, so no more tools can run. "
    "Using only the tool results above, tell the user what was done, what was found, and what is still left to do."
)
#: What to tell the user when the model was kept from answering and no tool had run.
STOPPED_MESSAGES: dict[str, str] = {
    "max_tokens": "The model reached its output limit before it could answer. Try asking for a shorter answer.",
    "content_filter": "The model's provider blocked this response with its content filter.",
}
#: What a call gets when an earlier call in the same batch stopped for the person: it may depend on what they decide.
SKIPPED_FOR_CONSENT = ToolExecutionOutcome(
    result='{"ok": false, "skipped": "Not run: waiting for the person to approve an earlier action in this turn."}',
    success=False,
)


def unreadable_arguments(tool_event: LLMEvent) -> ToolExecutionOutcome:
    """What a call gets when its arguments couldn't be read: it doesn't run, and the model is told why, so it can call
    again with what it meant instead of acting on a guess."""
    error = f"Not run: {tool_event.tool_input_error}. Call {tool_event.tool_name} again with its arguments as one JSON object."
    return ToolExecutionOutcome(result=json.dumps({"ok": False, "error": error}), success=False)


ASYNC_JOB_TIMEOUT_MESSAGE = (
    "Async tool job is still running after the maximum in-turn wait time. "
    "The response was not completed because the agent has not received the final tool result."
)


class AsyncToolJobStillRunningError(RuntimeError):
    pass


@dataclass(frozen=True)
class PromptRefreshNeeded:
    """Tools mutated core memory; rebuild the system prompt before the next call."""


@dataclass(frozen=True)
class TurnComplete:
    """The model has finished. `full_text` is everything it said to the user."""

    full_text: str
    #: Why the model last stopped (a `StopReason`): a normal end, or a limit that kept it from answering.
    stop_reason: str = "end_turn"


@dataclass(frozen=True)
class TurnPaused:
    """A tool stopped for the person's decision (a consent card), so the turn pauses here.

    `exchange` is everything the turn added to the model's context, exactly as the model saw it: what the turn carries
    on from once the person decides. `tool_use_id` is the call waiting on them.
    """

    exchange: list[ChatMessage]
    tool_use_id: str


@dataclass(frozen=True)
class TurnResume:
    """Carry on a paused turn: its exchange, with the waiting call's result now filled in."""

    exchange: list[ChatMessage]
    #: The paused turn's reply. It is the card in the chat; the resumed context leaves it out, as the exchange holds it.
    paused_reply_id: str


#: Everything `run_agentic_tool_loop` can yield.
LoopYield = SSEEvent | PromptRefreshNeeded | TurnPaused | TurnComplete


class LLMProvider(Protocol):
    def stream_response(
        self,
        context: list[ChatMessage],
        credentials: dict[Any, Any],
        tools: Optional[list[dict[Any, Any]]] = None,
        model: Optional[str] = None,
        *,
        cache_key: Optional[str] = None,
    ) -> AsyncIterator[LLMEvent]:
        ...


class ToolRouter(Protocol):
    async def execute(
        self,
        *,
        tool_name: str,
        tool_input: dict[str, Any],
        tool_use_id: str,
        state: AgentTurnState,
    ) -> ToolExecutionOutcome:
        ...


class TokenUsageRecorder(Protocol):
    def record_usage(
        self,
        *,
        owner_email: str,
        agent_id: str,
        llm_model: str,
        prompt_tokens: int,
        completion_tokens: int,
        cache_read_tokens: int = 0,
        cache_write_tokens: int = 0,
        api_key_id: Optional[str] = None,
    ) -> "TokenUsageRecord":
        ...


class Step(Enum):
    """Where a turn is. Only the driver in `run_agentic_tool_loop` moves a turn from one step to the next."""

    ASK_MODEL = auto()
    RUN_TOOLS = auto()
    SUMMARISE = auto()
    DONE = auto()
    STOPPED = auto()
    #: Waiting on the person; the turn carries on later from its exchange.
    PAUSED = auto()


@dataclass
class TokenTally:
    """Tokens model calls used, summed: what they cost, and how much of their input the vendor's cache served."""

    prompt_tokens: int = 0
    completion_tokens: int = 0
    cache_read_tokens: int = 0
    cache_write_tokens: int = 0

    @classmethod
    def of(cls, usage: LLMEvent | None) -> TokenTally:
        """One call's tally, empty when the provider reported no usage."""
        tally = cls()
        if usage is not None:
            tally.add(usage)
        return tally

    def add(self, usage: LLMEvent) -> None:
        self.prompt_tokens += usage.prompt_tokens
        self.completion_tokens += usage.completion_tokens
        self.cache_read_tokens += usage.cache_read_tokens
        self.cache_write_tokens += usage.cache_write_tokens

    def __str__(self) -> str:
        return (
            f"prompt_tokens={self.prompt_tokens} cache_read_tokens={self.cache_read_tokens} "
            f"cache_write_tokens={self.cache_write_tokens} completion_tokens={self.completion_tokens}"
        )


@dataclass
class _ModelCall:
    """What one model call produced. Each call gets a fresh one, so nothing carries over by accident."""

    text: str = ""
    tool_calls: list[LLMEvent] = field(default_factory=list)
    #: The reply as the next call is sent it: reasoning, text and tool calls in the model's order.
    reply: list[ContentBlock] = field(default_factory=list)
    stop_reason: str = "end_turn"


def next_step_after_call(call: _ModelCall, *, tools_ran: bool) -> Step:
    """Tool calls win over text, text over silence. Silence after tools asks for a summary."""
    if call.tool_calls:
        return Step.RUN_TOOLS
    if call.text.strip():
        return Step.DONE
    if tools_ran:
        return Step.SUMMARISE
    if call.stop_reason in STOPPED_MESSAGES:
        return Step.STOPPED
    # Nothing said and no tool ran: the turn answered some other way, such as by generating an image.
    return Step.DONE


async def run_agentic_tool_loop(
    *,
    provider: LLMProvider,
    context: list[ChatMessage],
    credentials: dict[Any, Any],
    tools: list[dict[Any, Any]],
    model: str,
    tool_router: ToolRouter,
    state: AgentTurnState,
    token_usage_service: Optional[TokenUsageRecorder] = None,
    resume_exchange: Optional[list[ChatMessage]] = None,
) -> AsyncIterator[LoopYield]:
    """Call the model, run whatever tools it asks for, repeat until it answers.

    The caller owns persisting the assistant message; everything streamed here
    is ready to hand to a client as-is. `resume_exchange` carries on a paused
    turn: its exchange, ending in the tool results the person's decision completed.
    """
    turn = _Turn(
        provider=provider,
        context=context,
        credentials=credentials,
        tools=tools,
        model=model,
        tool_router=tool_router,
        state=state,
        usage_service=token_usage_service or TokenUsageService(),
        exchange_start=len(context),
    )
    if resume_exchange:
        # A copy: the nudge below rides on its last message, and the caller's exchange is theirs
        context.extend(copy.deepcopy(resume_exchange))
        # This turn's prompt and history are built afresh, so the model sees something new before its reasoning
        drop_bound_reasoning(context)
        turn.tools_ran = True
        turn.nudge(POST_TOOL_CONTINUATION_PROMPT)
    step, call = Step.ASK_MODEL, _ModelCall()
    summary_prompt = FINAL_SUMMARY_PROMPT

    with use_turn_runtime(turn.runtime):
        while step not in (Step.DONE, Step.STOPPED, Step.PAUSED):
            match step:
                case Step.ASK_MODEL if turn.model_calls >= MAX_TOOL_ITERATIONS:
                    # A long run that hits the limit still tells the user what it did.
                    summary_prompt = ITERATION_LIMIT_SUMMARY_PROMPT
                    step = Step.SUMMARISE
                case Step.ASK_MODEL:
                    call = _ModelCall()
                    async for item in turn.call_model(call, step):
                        yield item
                    step = next_step_after_call(call, tools_ran=turn.tools_ran)
                case Step.RUN_TOOLS:
                    async for item in turn.run_tools(call):
                        yield item
                    step = Step.PAUSED if turn.paused_on else Step.ASK_MODEL
                case Step.SUMMARISE:
                    # With tools off, the only thing the model can do is answer.
                    drop_bound_reasoning(turn.context)
                    turn.nudge(summary_prompt)
                    call = _ModelCall()
                    async for item in turn.call_model(call, step):
                        yield item
                    # Even silence ends the turn here: the caller then records which tools ran.
                    step = Step.DONE

        log.info("Agent turn conversation=%s calls=%d %s", state.conversation_id, turn.model_calls, turn.usage)
        if step is Step.STOPPED:
            yield SSEEvent(event_type=SSEEventType.ERROR, content=STOPPED_MESSAGES[call.stop_reason])
            return
        if step is Step.PAUSED and turn.paused_on:
            yield TurnPaused(exchange=turn.take_exchange(), tool_use_id=turn.paused_on)

    yield TurnComplete(full_text=turn.full_text, stop_reason=call.stop_reason)


@dataclass
class _Turn:
    """One user turn's collaborators, and the few facts that span its model calls."""

    provider: LLMProvider
    context: list[ChatMessage]
    credentials: dict[Any, Any]
    tools: list[dict[Any, Any]]
    model: str
    tool_router: ToolRouter
    state: AgentTurnState
    usage_service: TokenUsageRecorder
    #: Where this turn's own messages start in `context`, after the system prompt, history and the user's message.
    exchange_start: int
    runtime: AgentTurnRuntime = field(default_factory=AgentTurnRuntime)

    model_calls: int = 0
    #: Every model call's tokens, logged when the turn ends: how a run's cost can be told from its logs.
    usage: TokenTally = field(default_factory=TokenTally)
    full_text: str = ""
    tools_ran: bool = False
    #: The call the person has to decide on before the turn can go on.
    paused_on: str | None = None
    #: The one instruction riding on the latest tool results, so the context never fills with copies.
    _nudge: tuple[ChatMessage, TextBlock] | None = None

    async def call_model(self, call: _ModelCall, step: Step) -> AsyncIterator[SSEEvent]:
        """Stream one model call into `call`. A summary call offers no tools and ignores any it is sent."""
        answer_only = step is Step.SUMMARISE
        self.model_calls += 1
        usage_event: LLMEvent | None = None

        tools = [] if answer_only else self.tools
        # Every call of a conversation starts with the previous call's context, so the vendor can serve it from cache.
        async for event in self.provider.stream_response(
            self.context, self.credentials, tools, self.model, cache_key=self.state.conversation_id
        ):
            if event.type == "tool_use" and answer_only:
                log.warning("Ignoring tool call %s made while tools were off", event.tool_name)
                continue
            add_to_reply(call.reply, event)

            if event.type == "text" and event.content:
                call.text += event.content
                self.full_text += event.content
                yield _text_event(event.content)

            elif event.type == "tool_use":
                call.tool_calls.append(event)
                yield _tool_call_start_event(event)

            elif event.type == "usage":
                usage_event = event

            elif event.type == "stop":
                call.stop_reason = event.content or "end_turn"

        log.info(
            "Agent loop call=%d step=%s stop=%s text_chars=%d tool_calls=%d reasoning=%d context_messages=%d "
            "context_chars=%d %s",
            self.model_calls,
            step.name,
            call.stop_reason,
            len(call.text),
            len(call.tool_calls),
            sum(isinstance(block, ReasoningBlock) for block in call.reply),
            len(self.context),
            _context_chars(self.context),
            TokenTally.of(usage_event),
        )

        if usage_event is not None:
            self.usage.add(usage_event)
            usage = await _record_token_usage(self.usage_service, self.state, usage_event)
            if usage is not None:
                yield usage

    async def run_tools(self, call: _ModelCall) -> AsyncIterator[LoopYield]:
        """Run the call's tools one after another, in the order the model asked for them."""
        append_assistant_reply(self.context, call.reply)

        tool_results: list[ToolResultBlock] = []
        refresh_prompt = False
        for tool_event in call.tool_calls:
            started_at: datetime | None = None
            if self.paused_on:
                outcome = SKIPPED_FOR_CONSENT
            elif tool_event.tool_input_error:
                log.warning("Not running %s: %s", tool_event.tool_name, tool_event.tool_input_error)
                outcome = unreadable_arguments(tool_event)
            else:
                started_at = datetime.now(timezone.utc)
                task = asyncio.create_task(self._execute_and_settle(tool_event))
                async for event in self.runtime.stream_while(task):
                    yield event
                outcome = task.result()
                if outcome.ends_turn:
                    self.paused_on = tool_event.tool_use_id

            refresh_prompt = refresh_prompt or outcome.refresh_prompt
            yield _tool_call_result_event(tool_event, outcome, started_at=started_at)
            tool_results.append(tool_result_block(tool_event.tool_use_id, outcome.result))

        append_user_tool_results(self.context, tool_results)
        self.tools_ran = True
        if not self.paused_on:
            self.nudge(POST_TOOL_CONTINUATION_PROMPT)

        if refresh_prompt:
            yield PromptRefreshNeeded()

    def take_exchange(self) -> list[ChatMessage]:
        """This turn's messages without the instruction riding on them: what a resumed turn starts from."""
        self._lift_nudge()
        return copy.deepcopy(self.context[self.exchange_start :])

    def nudge(self, text: str) -> None:
        """Put `text` on the latest tool results, taking it off wherever it rode before.

        It stays where it was while the context holds bound reasoning: moving it would change what that reasoning
        answered, and the vendor would refuse the request.
        """
        if not any(
            isinstance(block, ReasoningBlock) and block.bound for message in self.context for block in message.content
        ):
            self._lift_nudge()
        block = TextBlock(text=text)
        self.context[-1].content.append(block)
        self._nudge = (self.context[-1], block)

    def _lift_nudge(self) -> None:
        if self._nudge is not None:
            message, block = self._nudge
            message.content.remove(block)
            self._nudge = None

    async def _execute_and_settle(self, tool_event: LLMEvent) -> ToolExecutionOutcome:
        """Run one tool call, waiting out an async job so the model gets its real result."""
        outcome = await self.tool_router.execute(
            tool_name=tool_event.tool_name,
            tool_input=tool_event.tool_input,
            tool_use_id=tool_event.tool_use_id,
            state=self.state,
        )
        job = extract_async_job_status(outcome.result)
        if job is None or not job.pending:
            return outcome

        # The job runs as an in-process task and the loop already knows its id,
        # so wait for it here. Asking the model to drive a wait/check cycle cost
        # extra LLM round trips and put synthetic tool calls in the timeline.
        settled = await _await_async_job(job_id=job.job_id, tool_router=self.tool_router, state=self.state)
        # The job's end decides success, not its start: a job that failed must be counted as failed.
        finished = extract_async_job_status(settled.result)
        succeeded = settled.success and not (finished is not None and finished.failed)
        return replace(settled, success=succeeded, refresh_prompt=outcome.refresh_prompt or settled.refresh_prompt)


def _context_chars(context: list[ChatMessage]) -> int:
    """Roughly how much the model reads on this call, so a runaway context shows up in the logs."""
    return len(repr(context))


def _text_event(content: str) -> SSEEvent:
    return SSEEvent(event_type=SSEEventType.AGENT_RESPONSE_TO_USER, content=content)


def _tool_call_start_event(tool_event: LLMEvent) -> SSEEvent:
    display_name, display_args = derive_display_tool(tool_event.tool_name, tool_event.tool_input)
    return SSEEvent(
        event_type=SSEEventType.TOOL_CALL_START,
        content=f"Calling {tool_event.tool_name}...",
        tool_call_id=tool_event.tool_use_id,
        tool_name=tool_event.tool_name,
        tool_args=tool_event.tool_input,
        display_tool_name=display_name,
        display_tool_args=display_args,
    )


def _tool_call_result_event(
    tool_event: LLMEvent, outcome: ToolExecutionOutcome, *, started_at: datetime | None
) -> SSEEvent:
    """`started_at` is None for a call that never ran (skipped while the turn waits for consent)."""
    display_name, display_args = derive_display_tool(tool_event.tool_name, tool_event.tool_input)
    return SSEEvent(
        event_type=SSEEventType.TOOL_CALL_RESULT,
        content=outcome.result,
        tool_call_id=tool_event.tool_use_id,
        tool_name=tool_event.tool_name,
        success=outcome.success,
        display_tool_name=display_name,
        display_tool_args=display_args,
        started_at=started_at,
        completed_at=datetime.now(timezone.utc) if started_at else None,
    )


async def _record_token_usage(
    usage_service: TokenUsageRecorder,
    state: AgentTurnState,
    usage_event: LLMEvent,
) -> SSEEvent | None:
    """Once per LLM call, so a turn with several round trips records each one.

    Best-effort telemetry: never let it break the user-facing turn.
    """
    try:
        # Offloaded to a thread so a slow DynamoDB round trip never blocks the
        # shared event loop's other concurrent requests.
        day_record: Optional[TokenUsageRecord] = await asyncio.to_thread(
            usage_service.record_usage,
            owner_email=state.owner_email,
            agent_id=state.agent_id,
            llm_model=state.model_name,
            prompt_tokens=usage_event.prompt_tokens,
            completion_tokens=usage_event.completion_tokens,
            cache_read_tokens=usage_event.cache_read_tokens,
            cache_write_tokens=usage_event.cache_write_tokens,
            api_key_id=state.api_key_id,
        )
    except Exception:
        log.exception("Failed to record token usage for agent turn")
        return None

    if day_record is None:
        return None
    return SSEEvent(
        event_type=SSEEventType.TOKEN_USAGE_UPDATE,
        content="",
        llm_model=day_record.llm_model,
        prompt_tokens=day_record.prompt_tokens,
        completion_tokens=day_record.completion_tokens,
        total_tokens=day_record.total_tokens,
        call_count=day_record.call_count,
    )


async def _await_async_job(*, job_id: str, tool_router: ToolRouter, state: AgentTurnState) -> ToolExecutionOutcome:
    """Poll one tool job until it reaches a terminal state, returning that poll's outcome.

    Raises AsyncToolJobStillRunningError if it outlives the in-turn budget: the
    turn cannot produce an honest answer without the job's result.
    """
    deadline = time.monotonic() + ASYNC_TOOL_MAX_IN_TURN_WAIT_SECONDS
    attempt = 0
    refresh_prompt = False

    while True:
        await asyncio.sleep(ASYNC_JOB_POLL_SECONDS)
        attempt += 1
        outcome = await tool_router.execute(
            tool_name="check_tool_job",
            tool_input={"job_id": job_id},
            tool_use_id=f"job_wait_{job_id}_{attempt}",
            state=state,
        )
        refresh_prompt = refresh_prompt or outcome.refresh_prompt

        job = extract_async_job_status(outcome.result)
        if job is None or not job.pending:
            return replace(outcome, refresh_prompt=refresh_prompt)

        if time.monotonic() >= deadline:
            raise AsyncToolJobStillRunningError(ASYNC_JOB_TIMEOUT_MESSAGE)

        await emit_turn_event(
            SSEEvent(
                event_type=SSEEventType.LIFECYCLE_NOTIFICATION,
                content=job.progress_message or "Still working on it...",
            ),
            droppable=True,
        )
