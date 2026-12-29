"""The chat contract: what every provider's chat client implements, and the events it streams.

It sits outside `providers/` so the shared wire formats (`wire/`) can use it without loading every provider."""

import json
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from typing import AsyncIterator, Literal, Optional

from src.llm.messages import ChatMessage, ReasoningBlock


#: Why the model stopped, in the loop's words. Each provider maps its own reasons onto these.
StopReason = Literal["end_turn", "max_tokens", "content_filter"]


def stop_reason_of(raw: object, known: dict[str, StopReason]) -> StopReason:
    """A provider's raw reason in the loop's words. Anything that is not a limit is a normal end."""
    return known.get(str(raw or ""), "end_turn")


@dataclass
class LLMEvent:
    """
    Event emitted during LLM streaming.

    Types:
    - "text": Text content chunk
    - "tool_use": Tool call request from the model
    - "reasoning": A finished piece of the model's thinking, in `reasoning`, to send
      back with the rest of this reply on the turn's later calls
    - "stop": Stream completed. `content` is a `StopReason`, so the loop can tell a
      finished answer from one the model was cut off from giving.
    - "usage": Token usage for the call. A dedicated event type (rather than
      piggybacking on "stop") because providers don't all have usage available
      at the same point relative to their stop signal -- e.g. Bedrock's
      metadata/usage event arrives *after* messageStop in the wire protocol.
    """

    type: Literal["text", "tool_use", "reasoning", "stop", "usage"]
    content: str = ""
    tool_use_id: str = ""
    tool_name: str = ""
    tool_input: dict = field(default_factory=dict)
    thought_signature: bytes | None = None
    reasoning: ReasoningBlock | None = None
    #: Every input token of the call, however the vendor splits them: it reports cache hits and writes apart.
    prompt_tokens: int = 0
    completion_tokens: int = 0
    #: The parts of `prompt_tokens` the vendor read from its prompt cache, and wrote to it.
    cache_read_tokens: int = 0
    cache_write_tokens: int = 0
    #: Why a tool call's arguments couldn't be read. The loop doesn't run such a call; it tells the model instead.
    tool_input_error: str = ""

    @classmethod
    def thought(cls, maker: str, data: dict, *, bound: bool = False) -> "LLMEvent":
        return cls(type="reasoning", reasoning=ReasoningBlock(maker=maker, data=data, bound=bound))

    @classmethod
    def tool_call(
        cls, tool_use_id: str, tool_name: str, arguments: object, *, thought_signature: bytes | None = None
    ) -> "LLMEvent":
        """A tool call from its arguments as the vendor sent them: an object, a JSON string, or nothing at all."""
        tool_input, error = read_tool_arguments(arguments)
        return cls(
            type="tool_use",
            tool_use_id=tool_use_id,
            tool_name=tool_name,
            tool_input=tool_input,
            tool_input_error=error,
            thought_signature=thought_signature,
        )


#: How much of unreadable arguments the model is shown, so it can see what it sent.
ARGUMENTS_PREVIEW_CHARS = 200


def read_tool_arguments(arguments: object) -> tuple[dict, str]:
    """(the arguments, why they couldn't be read). Nothing is no arguments; anything but a JSON object is an error,
    never a guess: running a call with `{}` in place of what the model meant fails late, with the wrong message."""
    if arguments is None or arguments == "":
        return {}, ""
    if isinstance(arguments, dict):
        return arguments, ""
    if not isinstance(arguments, str):
        return {}, f"the arguments were a {type(arguments).__name__}, not a JSON object"
    try:
        parsed = json.loads(arguments)
    except json.JSONDecodeError as exc:
        return {}, f"the arguments were not valid JSON ({exc.msg}): {arguments[:ARGUMENTS_PREVIEW_CHARS]}"
    if not isinstance(parsed, dict):
        return {}, f"the arguments were a JSON {type(parsed).__name__}, not an object: {arguments[:ARGUMENTS_PREVIEW_CHARS]}"
    return parsed, ""


class LLMProvider(ABC):
    """
    Abstract base class for LLM providers.

    Providers are responsible for:
    1. Authenticating with the LLM service
    2. Formatting messages for the specific API
    3. Streaming responses back to the caller
    4. Handling tool use if tools are provided
    """

    #: The model a call with no `model` uses, or None when there is none (Ollama needs one chosen).
    default_model: Optional[str] = None

    @abstractmethod
    async def stream_response(
        self,
        messages: list[ChatMessage],
        credentials: dict,
        tools: Optional[list[dict]] = None,
        model: Optional[str] = None,
        *,
        cache_key: Optional[str] = None,
        reasoning_effort: Optional[str] = None,
    ) -> AsyncIterator[LLMEvent]:
        """
        Stream response events from the LLM.

        Args:
            messages: The conversation so far.
                     The first message with role='system' is the system prompt.
            credentials: Provider-specific credentials dict (e.g., {"access_key": "...", "secret_key": "..."})
            tools: Optional list of tool definitions for function calling
            model: Optional model name/id to use (provider-specific)
            cache_key: Names the conversation this call continues, so the vendor can reuse what it already read of
                it (its prompt cache). None for a one-off call, which a vendor that charges for cache writes then
                doesn't pay for.
            reasoning_effort: One of the model's `ModelInfo.reasoning_efforts`. None leaves the model's default.

        Yields:
            LLMEvent objects representing text chunks, tool calls, or stop signal

        Raises:
            Exception: If the API call fails
        """
        if False:
            yield LLMEvent(type="stop", content="end_turn")
        raise NotImplementedError
