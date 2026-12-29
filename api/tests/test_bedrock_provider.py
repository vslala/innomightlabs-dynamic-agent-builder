from __future__ import annotations

from src.llm.messages import ChatMessage
from src.llm.providers.bedrock.chat import BedrockProvider, usage_event
from tests.llm_doubles import chat_messages


def test_bedrock_provider_converts_canonical_messages() -> None:
    provider = BedrockProvider()

    converted = provider._convert_messages(
        chat_messages([
            {"role": "system", "content": "Use tools carefully."},
            {"role": "user", "content": "List buckets"},
            {
                "role": "assistant",
                "content": [
                    {
                        "type": "tool_use",
                        "id": "call_1",
                        "name": "run_aws",
                        "input": {"argv": ["s3api", "list-buckets"]},
                        "thought_signature": b"bedrock-signature",
                    }
                ],
            },
            {
                "role": "user",
                "content": [
                    {
                        "type": "tool_result",
                        "tool_use_id": "call_1",
                        "content": '{"Buckets": []}',
                    }
                ],
            },
        ])
    )

    assert converted.system_prompt == "Use tools carefully."
    assert converted.messages == [
        {"role": "user", "content": [{"text": "List buckets"}]},
        {
            "role": "assistant",
            "content": [
                {
                    "toolUse": {
                        "toolUseId": "call_1",
                        "name": "run_aws",
                        "input": {"argv": ["s3api", "list-buckets"]},
                        "thoughtSignature": b"bedrock-signature",
                    }
                }
            ],
        },
        {
            "role": "user",
            "content": [
                {
                    "toolResult": {
                        "toolUseId": "call_1",
                        "content": [{"text": '{"Buckets": []}'}],
                    }
                }
            ],
        },
    ]


def test_bedrock_provider_normalizes_function_tools() -> None:
    provider = BedrockProvider()

    tools = provider._normalize_tools(
        [
            {
                "type": "function",
                "name": "search",
                "description": "Search records",
                "parameters": {"type": "object", "properties": {"query": {"type": "string"}}},
            }
        ]
    )

    assert tools == [
        {
            "toolSpec": {
                "name": "search",
                "description": "Search records",
                "inputSchema": {
                    "json": {"type": "object", "properties": {"query": {"type": "string"}}}
                },
            }
        }
    ]


async def test_bedrock_provider_yields_usage_event_from_metadata(monkeypatch) -> None:
    provider = BedrockProvider()
    monkeypatch.setattr(provider, "get_model_id", lambda *args: "test-model-id")

    class FakeBedrockRuntimeClient:
        def converse_stream(self, **kwargs):
            return {
                "stream": [
                    {"messageStop": {"stopReason": "end_turn"}},
                    {
                        "metadata": {
                            "usage": {
                                "inputTokens": 7,
                                "outputTokens": 3,
                                "totalTokens": 10,
                            }
                        }
                    },
                ]
            }

    monkeypatch.setattr(
        "src.llm.providers.bedrock.chat.boto3.client",
        lambda **kwargs: FakeBedrockRuntimeClient(),
    )

    events = [
        event
        async for event in provider.stream_response(
            messages=chat_messages([{"role": "user", "content": "hi"}]),
            credentials={"access_key": "a", "secret_key": "b"},
            tools=None,
            model="claude-3-7-sonnet",
        )
    ]

    usage_events = [event for event in events if event.type == "usage"]
    assert len(usage_events) == 1
    assert usage_events[0].prompt_tokens == 7
    assert usage_events[0].completion_tokens == 3


def test_the_prompt_counts_the_tokens_bedrock_read_from_and_wrote_to_the_cache() -> None:
    usage = usage_event({"inputTokens": 10, "outputTokens": 3, "cacheReadInputTokens": 900, "cacheWriteInputTokens": 90})

    assert (usage.prompt_tokens, usage.completion_tokens) == (1000, 3)
    assert (usage.cache_read_tokens, usage.cache_write_tokens) == (900, 90)


async def test_claudes_reasoning_through_bedrock_is_kept_bound_and_sent_back(monkeypatch) -> None:
    provider = BedrockProvider()
    monkeypatch.setattr(provider, "get_model_id", lambda *args: "claude-id")
    requests: list[dict] = []

    def delta(**reasoning):
        return {"contentBlockDelta": {"delta": {"reasoningContent": reasoning}}}

    class Client:
        def converse_stream(self, **kwargs):
            requests.append(kwargs)
            stop = {"contentBlockStop": {}}
            return {
                "stream": [
                    delta(text="Add "), delta(text="them."), delta(signature="sig"), stop,
                    delta(redactedContent=b"\x00hidden"), stop,
                    {"contentBlockDelta": {"delta": {"text": "Done."}}}, stop,
                ]
            }

    monkeypatch.setattr("src.llm.providers.bedrock.chat.boto3.client", lambda **kwargs: Client())
    call = {"credentials": {"access_key": "a", "secret_key": "b"}}

    events = [e async for e in provider.stream_response(messages=[], **call)]
    reasoning = [event.reasoning for event in events if event.reasoning]
    reply = ChatMessage(role="assistant", content=reasoning)
    assert [e async for e in provider.stream_response(messages=[reply], **call)]

    assert [block.bound for block in reasoning] == [True, True]
    assert requests[1]["messages"][0]["content"] == [
        {"reasoningContent": {"reasoningText": {"text": "Add them.", "signature": "sig"}}},
        {"reasoningContent": {"redactedContent": b"\x00hidden"}},
    ]
