"""Adding a tool round to the context: the calls the model made, then what they returned."""

from __future__ import annotations

from src.llm.chat import LLMEvent
from src.llm.messages import ChatMessage, ContentBlock, TextBlock, ToolResultBlock, ToolUseBlock


def append_assistant_tool_uses(
    context: list[ChatMessage],
    *,
    iteration_text: str = "",
    tool_events: list[LLMEvent],
) -> None:
    content: list[ContentBlock] = [TextBlock(text=iteration_text)] if iteration_text.strip() else []
    content += [tool_use_block(event) for event in tool_events]
    context.append(ChatMessage(role="assistant", content=content))


def append_user_tool_results(context: list[ChatMessage], tool_results: list[ToolResultBlock]) -> None:
    context.append(ChatMessage(role="user", content=[*tool_results]))


def tool_use_block(event: LLMEvent) -> ToolUseBlock:
    return ToolUseBlock(
        id=event.tool_use_id,
        name=event.tool_name,
        input=event.tool_input,
        thought_signature=event.thought_signature,
    )


def tool_result_block(tool_use_id: str, result: str) -> ToolResultBlock:
    return ToolResultBlock(tool_use_id=tool_use_id, content=result)


def with_tool_result(exchange: list[ChatMessage], tool_use_id: str, result: str) -> list[ChatMessage]:
    """The exchange with one call's result replaced: how a paused turn learns what the person decided."""
    for message in reversed(exchange):
        for index, block in enumerate(message.content):
            if isinstance(block, ToolResultBlock) and block.tool_use_id == tool_use_id:
                message.content[index] = tool_result_block(tool_use_id, result)
                return exchange
    raise ValueError(f"The exchange has no result for tool call {tool_use_id}")
