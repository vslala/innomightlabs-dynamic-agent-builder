"""Adding to a turn's context: the model's reply, then what its tool calls returned."""

from __future__ import annotations

from src.llm.chat import LLMEvent
from src.llm.messages import (
    ChatMessage,
    ContentBlock,
    ReasoningBlock,
    TextBlock,
    ToolResultBlock,
    ToolUseBlock,
)


def add_to_reply(reply: list[ContentBlock], event: LLMEvent) -> None:
    """One streamed event onto the reply being rebuilt, in the order the model produced it. Vendors take the reply
    back in that order: reasoning stays beside the call it led to."""
    if event.type == "text" and event.content:
        if reply and isinstance(reply[-1], TextBlock):
            reply[-1].text += event.content
        else:
            reply.append(TextBlock(text=event.content))
    elif event.type == "tool_use":
        reply.append(tool_use_block(event))
    elif event.type == "reasoning" and event.reasoning:
        reply.append(event.reasoning)


def append_assistant_reply(context: list[ChatMessage], reply: list[ContentBlock]) -> None:
    # Vendors refuse a text block with nothing in it
    content = [block for block in reply if not (isinstance(block, TextBlock) and not block.text.strip())]
    context.append(ChatMessage(role="assistant", content=content))


def append_user_tool_results(context: list[ChatMessage], tool_results: list[ToolResultBlock]) -> None:
    context.append(ChatMessage(role="user", content=[*tool_results]))


def drop_bound_reasoning(context: list[ChatMessage]) -> None:
    """Call on any change to the system prompt, the tools or an earlier message: the vendor of bound reasoning refuses
    the whole request if it goes back with anything changed."""
    for message in context:
        message.content = [
            block for block in message.content if not (isinstance(block, ReasoningBlock) and block.bound)
        ]


def replace_system_prompt(context: list[ChatMessage], prompt: str) -> None:
    fresh = ChatMessage.of("system", prompt)
    if fresh != context[0]:
        context[0] = fresh
        drop_bound_reasoning(context)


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
