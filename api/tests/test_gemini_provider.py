from types import SimpleNamespace

import pytest
from google.genai import types

from src.crypto import encrypt
from src.llm.messages import ChatMessage, ReasoningBlock, TextBlock
from src.llm.providers import provider as provider_named
from src.llm.chat import LLMEvent
from src.llm.providers.gemini.catalog import GeminiCatalog
from src.llm.providers.gemini.chat import GeminiProvider
from src.settings.models import ProviderSettings
from tests.llm_doubles import chat_messages
from tests.mock_data import account_for


class FakeGeminiModel:
    def __init__(self, name, display_name, supported_actions):
        self.name = name
        self.display_name = display_name
        self.supported_actions = supported_actions


def test_gemini_provider_converts_messages_and_tool_results():
    provider = GeminiProvider()

    converted = provider._convert_messages(
        chat_messages([
            {"role": "system", "content": "Be concise."},
            {"role": "user", "content": "Check alex@example.com"},
            {
                "role": "assistant",
                "content": [
                    {"type": "tool_use", "id": "call_1", "name": "get_account_status", "input": {"email": "alex@example.com"}, "thought_signature": b"gemini-signature"}
                ],
            },
            {
                "role": "user",
                "content": [
                    {"type": "tool_result", "tool_use_id": "call_1", "content": '{"status": "active"}'}
                ],
            },
        ])
    )

    assert converted.system_instruction == "Be concise."
    assert [content.role for content in converted.messages] == ["user", "model", "user"]
    assert converted.messages[0].parts[0].text == "Check alex@example.com"
    assert converted.messages[1].parts[0].function_call.name == "get_account_status"
    assert converted.messages[1].parts[0].function_call.args == {"email": "alex@example.com"}
    assert converted.messages[1].parts[0].thought_signature == b"gemini-signature"
    assert converted.messages[2].parts[0].function_response.name == "get_account_status"
    assert converted.messages[2].parts[0].function_response.response == {"status": "active"}


def test_gemini_provider_normalizes_function_and_custom_tools():
    provider = GeminiProvider()

    tools = provider._normalize_tools(
        [
            {
                "type": "function",
                "name": "search",
                "description": "Search records",
                "parameters": {"type": "object", "properties": {"query": {"type": "string"}}},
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

    assert tools is not None
    declarations = tools[0].function_declarations
    assert declarations is not None
    assert [declaration.name for declaration in declarations] == ["search", "remember"]
    assert declarations[0].parameters_json_schema == {
        "type": "object",
        "properties": {"query": {"type": "string"}},
    }


def test_gemini_provider_extracts_text_and_tool_use_events_from_chunk():
    provider = GeminiProvider()
    function_call_part = types.Part.from_function_call(
        name="get_account_status",
        args={"email": "alex@example.com"},
    )
    function_call_part.thought_signature = b"gemini-signature"
    chunk = types.GenerateContentResponse(
        candidates=[
            types.Candidate(
                content=types.Content(
                    role="model",
                    parts=[
                        types.Part.from_text(text="Hello"),
                        function_call_part,
                    ],
                )
            )
        ]
    )

    events = provider._events_from_chunk(chunk, set())

    assert events[0] == LLMEvent(type="text", content="Hello")
    assert events[1].type == "tool_use"
    assert events[1].tool_name == "get_account_status"
    assert events[1].tool_input == {"email": "alex@example.com"}
    assert events[1].tool_use_id.startswith("gemini-get_account_status-")
    assert events[1].thought_signature == b"gemini-signature"


def test_gemini_chats_through_its_provider_definition():
    provider = provider_named("Gemini").chat

    assert isinstance(provider, GeminiProvider)


def test_gemini_models_are_loaded_from_google_genai(monkeypatch):
    captured = {}

    class FakeModels:
        def list(self, config):
            captured["config"] = config
            return [
                FakeGeminiModel("models/gemini-2.5-pro", "Gemini 2.5 Pro", ["generateContent"]),
                FakeGeminiModel("models/text-embedding-004", "Text Embedding 004", ["embedContent"]),
                FakeGeminiModel("models/gemini-2.5-flash", "Gemini 2.5 Flash", ["generateContent"]),
            ]

    class FakeClient:
        def __init__(self, api_key):
            captured["api_key"] = api_key
            self.models = FakeModels()

    monkeypatch.setattr("google.genai.Client", FakeClient)
    provider_settings = ProviderSettings(
        account_id=account_for("owner@example.com"),
        provider_name="Gemini",
        encrypted_credentials=encrypt('{"api_key": "gemini-key"}'),
    )

    models = GeminiCatalog().list_models(provider_settings)

    assert captured["api_key"] == "gemini-key"
    assert captured["config"] == {"page_size": 1000, "query_base": True}
    assert [model.model_name for model in models] == ["gemini-2.5-flash", "gemini-2.5-pro"]
    assert [model.display_name for model in models] == [
        "[Gemini] Gemini 2.5 Flash",
        "[Gemini] Gemini 2.5 Pro",
    ]


async def test_gemini_provider_yields_usage_event_from_last_non_null_chunk(monkeypatch):
    # Verified against installed google-genai==2.19.0:
    # GenerateContentResponseUsageMetadata has prompt_token_count,
    # candidates_token_count, and total_token_count fields.
    usage_metadata = types.GenerateContentResponseUsageMetadata(
        prompt_token_count=10,
        candidates_token_count=5,
        total_token_count=15,
    )
    chunk_without_usage = types.GenerateContentResponse(
        candidates=[
            types.Candidate(
                content=types.Content(role="model", parts=[types.Part.from_text(text="Hel")]),
            )
        ],
    )
    chunk_with_usage = types.GenerateContentResponse(
        candidates=[
            types.Candidate(
                content=types.Content(role="model", parts=[types.Part.from_text(text="lo")]),
                finish_reason="STOP",
            )
        ],
        usage_metadata=usage_metadata,
    )

    class FakeAioModels:
        def generate_content_stream(self, *, model, contents, config):
            async def _gen():
                yield chunk_without_usage
                yield chunk_with_usage

            return _gen()

    class FakeClient:
        def __init__(self, api_key):
            self.aio = SimpleNamespace(models=FakeAioModels())

    monkeypatch.setattr("google.genai.Client", FakeClient)

    provider = GeminiProvider()
    events = [
        event
        async for event in provider.stream_response(
            messages=chat_messages([{"role": "user", "content": "hi"}]),
            credentials={"api_key": "test-key"},
            tools=None,
            model="gemini-2.5-flash",
        )
    ]

    usage_events = [event for event in events if event.type == "usage"]
    assert len(usage_events) == 1
    assert usage_events[0].prompt_tokens == 10
    assert usage_events[0].completion_tokens == 5
    # The usage event is yielded once, after the stream ends, using the last
    # non-null usage_metadata seen (not the first, which had none).
    assert events[-2] is usage_events[0]
    assert events[-1].type == "stop"


def test_gemini_models_fallback_when_live_list_fails(monkeypatch):
    class FailingClient:
        def __init__(self, api_key):
            raise RuntimeError("not available")

    monkeypatch.setattr("google.genai.Client", FailingClient)
    provider_settings = ProviderSettings(
        account_id=account_for("owner@example.com"),
        provider_name="Gemini",
        encrypted_credentials=encrypt('{"api_key": "gemini-key"}'),
    )

    models = GeminiCatalog().list_models(provider_settings)

    assert [model.model_name for model in models] == ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.5-flash-image"]


def test_gemini_leaves_out_another_models_reasoning():
    reply = ChatMessage(
        role="assistant",
        content=[ReasoningBlock(maker="openai/gpt", data={}), TextBlock(text="Looking.")],
    )

    [content] = GeminiProvider()._convert_messages([reply]).messages

    assert [part.text for part in content.parts] == ["Looking."]


@pytest.mark.parametrize(("effort", "level"), [("low", "LOW"), ("xhigh", "xhigh"), (None, None)])
async def test_a_chosen_effort_is_sent_as_the_thinking_level(monkeypatch, effort, level):
    sent: list = []

    class FakeAioModels:
        def generate_content_stream(self, *, model, contents, config):
            sent.append(config.thinking_config)

            async def _gen():
                return
                yield

            return _gen()

    monkeypatch.setattr("google.genai.Client", lambda api_key: SimpleNamespace(aio=SimpleNamespace(models=FakeAioModels())))

    async for _ in GeminiProvider().stream_response(
        messages=chat_messages([{"role": "user", "content": "hi"}]),
        credentials={"api_key": "k"},
        model="gemini-3.8-flash",
        reasoning_effort=effort,
    ):
        pass

    assert (sent[0].thinking_level.value if sent[0] else None) == level
