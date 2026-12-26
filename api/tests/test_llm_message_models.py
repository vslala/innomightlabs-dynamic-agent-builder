from __future__ import annotations

from src.llm.messages import (
    ChatMessage,
    ImageBlock,
    TextBlock,
    ToolResultBlock,
    ToolUseBlock,
    split_system_messages,
)
from src.llm.tools import normalize_anthropic_tools, normalize_tool_definitions


def test_system_messages_are_split_from_the_conversation() -> None:
    reply = ChatMessage.of("assistant", "Checking.")

    split = split_system_messages([ChatMessage.of("system", "Be concise."), reply])

    assert split.system_prompt == "Be concise."
    assert split.conversation == [reply]


def test_a_messages_text_leaves_out_its_tool_calls() -> None:
    message = ChatMessage(
        role="assistant",
        content=[TextBlock(text="Checking."), ToolUseBlock(id="call_1", name="lookup", input={})],
    )

    assert message.text == "Checking."


def test_a_dumped_message_reads_back_with_the_same_block_types() -> None:
    message = ChatMessage(
        role="user",
        content=[ToolResultBlock(tool_use_id="call_1", content="found"), ImageBlock(media_type="image/png", data=b"png")],
    )

    assert ChatMessage.model_validate(message.model_dump()) == message


def test_normalize_tool_definitions_accepts_function_and_custom_shapes() -> None:
    tools = normalize_tool_definitions(
        [
            {
                "type": "function",
                "name": "search",
                "description": "Search records",
                "parameters": {"type": "object", "properties": {"q": {"type": "string"}}},
                "strict": True,
            },
            {
                "custom": {
                    "name": "remember",
                    "description": "Store memory",
                    "input_schema": {"type": "object", "properties": {}},
                }
            },
        ]
    )

    assert [tool.name for tool in tools] == ["search", "remember"]
    assert tools[0].strict is True
    assert tools[0].to_openai()["parameters"] == {
        "type": "object",
        "properties": {"q": {"type": "string"}},
    }
    assert tools[1].to_anthropic()["input_schema"] == {"type": "object", "properties": {}}


def test_normalize_anthropic_tools_preserves_provider_native_tools() -> None:
    tools = normalize_anthropic_tools(
        [
            {"type": "web_search_20250305", "name": "web_search"},
            {"custom": {"name": "lookup", "input_schema": {"type": "object"}}},
        ]
    )

    assert tools == [
        {"type": "web_search_20250305", "name": "web_search"},
        {"name": "lookup", "description": "", "input_schema": {"type": "object"}},
    ]
