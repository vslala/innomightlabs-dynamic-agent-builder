from src.agents.loop_context import append_assistant_tool_uses, append_user_tool_results, tool_result_block
from src.llm.chat import LLMEvent
from src.llm.messages import ChatMessage, TextBlock, ToolResultBlock, ToolUseBlock


def _call(**fields) -> LLMEvent:
    return LLMEvent(
        type="tool_use",
        tool_name="lookup_customer",
        tool_input={"customer_id": "cus_123"},
        tool_use_id="tooluse_1",
        **fields,
    )


def test_a_round_of_tool_calls_is_one_assistant_message_after_what_it_said():
    context: list[ChatMessage] = []

    append_assistant_tool_uses(context, iteration_text="I will check.", tool_events=[_call()])

    assert context == [
        ChatMessage(
            role="assistant",
            content=[
                TextBlock(text="I will check."),
                ToolUseBlock(id="tooluse_1", name="lookup_customer", input={"customer_id": "cus_123"}),
            ],
        )
    ]


def test_a_tool_call_keeps_its_thought_signature():
    context: list[ChatMessage] = []

    append_assistant_tool_uses(context, tool_events=[_call(thought_signature=b"gemini-signature")])

    [block] = context[0].content
    assert isinstance(block, ToolUseBlock) and block.thought_signature == b"gemini-signature"


def test_tool_results_are_one_user_message():
    context: list[ChatMessage] = []

    append_user_tool_results(context, [tool_result_block("tooluse_1", "customer found")])

    assert context == [
        ChatMessage(role="user", content=[ToolResultBlock(tool_use_id="tooluse_1", content="customer found")])
    ]
