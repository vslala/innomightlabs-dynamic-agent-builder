from src.agents.loop_context import (
    add_to_reply,
    append_assistant_reply,
    append_user_tool_results,
    drop_bound_reasoning,
    replace_system_prompt,
    tool_result_block,
)
from src.llm.chat import LLMEvent
from src.llm.messages import ChatMessage, ContentBlock, ReasoningBlock, TextBlock, ToolResultBlock, ToolUseBlock


def _call(**fields) -> LLMEvent:
    return LLMEvent(
        type="tool_use",
        tool_name="lookup_customer",
        tool_input={"customer_id": "cus_123"},
        tool_use_id="tooluse_1",
        **fields,
    )


def _reply(*events: LLMEvent) -> list[ContentBlock]:
    reply: list[ContentBlock] = []
    for event in events:
        add_to_reply(reply, event)
    return reply


def _said(content: str) -> LLMEvent:
    return LLMEvent(type="text", content=content)


def test_a_reply_is_one_assistant_message_in_the_models_order():
    context: list[ChatMessage] = []
    reply = _reply(LLMEvent.thought("v/m", {"n": 1}), _said("I will "), _said("check."), _call())

    append_assistant_reply(context, reply)

    assert context == [
        ChatMessage(
            role="assistant",
            content=[
                ReasoningBlock(maker="v/m", data={"n": 1}),
                TextBlock(text="I will check."),
                ToolUseBlock(id="tooluse_1", name="lookup_customer", input={"customer_id": "cus_123"}),
            ],
        )
    ]


def test_text_with_nothing_in_it_is_left_out_of_the_reply():
    context: list[ChatMessage] = []

    append_assistant_reply(context, _reply(_said("\n\n"), _call()))

    assert [block.type for block in context[0].content] == ["tool_use"]


def test_a_tool_call_keeps_its_thought_signature():
    [block] = _reply(_call(thought_signature=b"gemini-signature"))

    assert isinstance(block, ToolUseBlock) and block.thought_signature == b"gemini-signature"


def _reasoned_context() -> list[ChatMessage]:
    reasoning: list[ContentBlock] = [
        ReasoningBlock(maker="a/m", data={"n": 1}, bound=True),
        ReasoningBlock(maker="b/m", data={"n": 2}),
    ]
    return [ChatMessage.of("system", "Be helpful"), ChatMessage(role="assistant", content=reasoning)]


def test_only_bound_reasoning_is_dropped():
    context = _reasoned_context()

    drop_bound_reasoning(context)

    assert context[1].content == [ReasoningBlock(maker="b/m", data={"n": 2})]


def test_a_new_system_prompt_drops_bound_reasoning_and_the_same_one_keeps_it():
    context = _reasoned_context()

    replace_system_prompt(context, "Be helpful")
    assert len(context[1].content) == 2

    replace_system_prompt(context, "Be helpful. The user likes tea.")
    assert context[0].text == "Be helpful. The user likes tea."
    assert [block.type for block in context[1].content] == ["reasoning"]


def test_tool_results_are_one_user_message():
    context: list[ChatMessage] = []

    append_user_tool_results(context, [tool_result_block("tooluse_1", "customer found")])

    assert context == [
        ChatMessage(role="user", content=[ToolResultBlock(tool_use_id="tooluse_1", content="customer found")])
    ]
