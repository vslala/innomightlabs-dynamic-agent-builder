import base64

from anthropic import AsyncAnthropic
from dataclasses import dataclass
from typing import Any, AsyncIterator, Optional, cast

from src.llm.messages import (
    ChatMessage,
    ContentBlock,
    ImageBlock,
    ReasoningBlock,
    TextBlock,
    ToolUseBlock,
    readable_by,
    reasoning_maker,
    split_system_messages,
)
from src.llm.chat import LLMEvent, LLMProvider, StopReason, stop_reason_of
from src.llm.tools import normalize_anthropic_tools
import logging

log = logging.getLogger(__name__)

# Room for a long final summary after a tool-heavy turn.
MAX_OUTPUT_TOKENS = 16_000
ANTHROPIC_STOP_REASONS: dict[str, StopReason] = {"max_tokens": "max_tokens", "refusal": "content_filter"}


@dataclass(frozen=True)
class AnthropicRequestInput:
    system_prompt: str | None
    messages: list[dict[str, Any]]


class AnthropicProvider(LLMProvider):
    default_model = "claude-sonnet-4-5-20250929"

    def _extract_system_and_messages(self, messages: list[ChatMessage]) -> AnthropicRequestInput:
        split = split_system_messages(messages)
        return AnthropicRequestInput(
            system_prompt=split.system_prompt,
            messages=self._convert_messages(split.conversation),
        )

    def _convert_messages(self, messages: list[ChatMessage]) -> list[dict[str, Any]]:
        return [
            {
                "role": message.role,
                "content": [self._convert_content_block(block) for block in message.content],
            }
            for message in messages
        ]

    def _convert_content_block(self, block: ContentBlock) -> dict[str, Any]:
        if isinstance(block, TextBlock):
            return {"type": "text", "text": block.text}
        if isinstance(block, ReasoningBlock):
            return dict(block.data)
        if isinstance(block, ImageBlock):
            return {
                "type": "image",
                "source": {
                    "type": "base64",
                    "media_type": block.media_type,
                    "data": base64.b64encode(block.data).decode("ascii"),
                },
            }
        if isinstance(block, ToolUseBlock):
            return {
                "type": "tool_use",
                "id": block.id,
                "name": block.name,
                "input": block.input,
            }
        return {
            "type": "tool_result",
            "tool_use_id": block.tool_use_id,
            "content": block.content,
        }

    def _normalize_tools(self, tools: list[dict]) -> list[dict]:
        return normalize_anthropic_tools(tools)
    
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
        Stream response from Anthropic API directly.

        Args:
            messages: The conversation so far
            credentials: Dict with 'api_key' key
            tools: Optional list of tool definitions for function calling
            model: Optional model name (e.g., 'claude-sonnet-4-5', 'claude-haiku-4-5')

        Yields:
            LLMEvent objects for text, tool_use, or stop
        """
        model_id = model or self.default_model
        
        # Extract API key
        api_key = credentials.get("api_key")
        if not api_key:
            raise ValueError("Missing required credential: 'api_key'")

        client = AsyncAnthropic(api_key=api_key)

        maker = reasoning_maker("anthropic", model_id)
        request_input = self._extract_system_and_messages(readable_by(messages, maker))

        # Build request parameters
        request_params: dict[str, Any] = {
            "model": model_id,
            "messages": request_input.messages,
            "max_tokens": MAX_OUTPUT_TOKENS,
        }

        # Add system prompt if provided
        if request_input.system_prompt:
            request_params["system"] = request_input.system_prompt

        if reasoning_effort:
            # Not yet a parameter of the installed SDK
            request_params["extra_body"] = {"output_config": {"effort": reasoning_effort}}

        # Add tools if provided
        if tools:
            request_params["tools"] = self._normalize_tools(tools)

        if cache_key:
            mark_cache_breakpoints(request_input.messages)

        log.info(
            f"Calling Anthropic API with model {model_id}, "
            f"{len(request_input.messages)} messages, {len(tools) if tools else 0} tools"
        )

        try:
            # Call Anthropic streaming API
            async with client.messages.stream(**cast(Any, request_params)) as stream:
                async for event in stream:
                    if event.type == "content_block_delta":
                        text_delta = getattr(event.delta, "text", None)
                        if text_delta is not None:
                            yield LLMEvent(type="text", content=text_delta)

                    elif event.type == "content_block_stop":
                        # The SDK hands over each block whole as it closes. Asking it for the final message here
                        # would read the rest of the stream, losing every later block, the usage and the stop.
                        block = cast(Any, event).content_block
                        if block.type == "tool_use":
                            yield LLMEvent.tool_call(block.id, block.name, block.input)
                        # Claude's newer models think unasked, and want it back exactly as it came
                        elif block.type in ("thinking", "redacted_thinking"):
                            yield LLMEvent.thought(maker, block.model_dump(mode="json"), bound=True)

                    elif event.type == "message_stop":
                        final_message = await stream.get_final_message()
                        stop_reason = final_message.stop_reason
                        log.info(f"Anthropic stream completed: {stop_reason}")
                        yield LLMEvent(type="stop", content=stop_reason_of(stop_reason, ANTHROPIC_STOP_REASONS))
                        yield usage_event(final_message.usage)

        except Exception as e:
            log.error(f"Anthropic API error: {e}", exc_info=True)
            raise


#: Anthropic caches only up to blocks marked `cache_control`; a later call reads what an earlier one marked.
CACHE_BREAKPOINT = {"type": "ephemeral"}


def mark_cache_breakpoints(messages: list[dict[str, Any]]) -> None:
    """Mark the newest message's last two blocks, so the next call of the conversation finds this one's prefix.

    Two, because the agent loop's instruction to carry on rides as the last block of the newest tool results and
    usually moves on every call (`_Turn.nudge`): a prefix that ends with it is never sent again, while the block before it is.
    A later call looks back up to 20 blocks from its own marks for one an earlier call wrote, and a loop call adds two.
    """
    if not messages:
        return
    for block in messages[-1]["content"][-2:]:
        block["cache_control"] = CACHE_BREAKPOINT


def usage_event(usage: Any) -> LLMEvent:
    """Anthropic's `input_tokens` leaves out what it read from or wrote to the cache; `prompt_tokens` counts it all."""
    cache_read = getattr(usage, "cache_read_input_tokens", None) or 0
    cache_write = getattr(usage, "cache_creation_input_tokens", None) or 0
    return LLMEvent(
        type="usage",
        prompt_tokens=usage.input_tokens + cache_read + cache_write,
        completion_tokens=usage.output_tokens,
        cache_read_tokens=cache_read,
        cache_write_tokens=cache_write,
    )
