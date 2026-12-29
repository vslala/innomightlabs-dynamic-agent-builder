"""What each provider's catalog says its models can do, from the vendor's own fields or a dated rule."""

from __future__ import annotations

from types import SimpleNamespace

import httpx
import pytest

from src.config import settings
from src.llm.models import ModelCapability, chat_capabilities, efforts_of_family
from src.llm.providers.anthropic.catalog import reads_images as anthropic_reads_images
from src.llm.providers.anthropic.catalog import reasoning_efforts as anthropic_reasoning_efforts
from src.llm.providers.gemini.catalog import REASONING_EFFORTS as GEMINI_EFFORTS
from src.llm.providers.grok.catalog import REASONING_EFFORTS as GROK_EFFORTS
from src.llm.providers.bedrock.catalog import reads_images as bedrock_reads_images
from src.llm.providers.gemini.catalog import reads_images as gemini_reads_images
from src.llm.providers.ollama import catalog as ollama_catalog
from src.llm.providers.ollama.connection import OllamaConnection
from src.llm.providers.openai.catalog import openai_model
from src.llm.providers.openai.catalog import reasoning_efforts as codex_reasoning_efforts
from src.llm.providers.openai.catalog import reads_images as codex_reads_images
from src.llm.providers.openai_api.catalog import OpenAIAPICatalog
from src.llm.providers.openai_api.catalog import reads_images as openai_api_reads_images
from src.settings.models import ProviderSettings


def test_anthropic_trusts_the_reported_capability() -> None:
    model = SimpleNamespace(id="claude-x", capabilities={"image_input": {"supported": False}})

    assert anthropic_reads_images(model) is False


def test_anthropic_falls_back_to_the_claude_family_when_capabilities_are_null() -> None:
    assert anthropic_reads_images(SimpleNamespace(id="claude-sonnet-4", capabilities=None)) is True


def test_bedrock_reads_the_input_modalities() -> None:
    assert bedrock_reads_images({"inputModalities": ["TEXT", "IMAGE"]}) is True
    assert bedrock_reads_images({"inputModalities": ["TEXT"]}) is False
    assert bedrock_reads_images({}) is False


def test_codex_reads_modalities_and_assumes_images_when_missing() -> None:
    assert codex_reads_images({"input_modalities": ["text"]}) is False
    assert codex_reads_images({"input_modalities": ["text", "image"]}) is True
    assert codex_reads_images({}) is True


@pytest.mark.parametrize(("model_id", "expected"), [("gpt-5.5", True), ("gpt-4o", True), ("o3-mini", True), ("gpt-3.5", False)])
def test_openai_api_models_are_matched_by_family(model_id: str, expected: bool) -> None:
    assert openai_api_reads_images(model_id) is expected


@pytest.mark.parametrize(
    ("model_id", "expected"),
    [("gemini-2.5-flash", True), ("gemini-embedding-001", False), ("imagen-4", False), ("gemma-3", False)],
)
def test_gemini_chat_models_read_images(model_id: str, expected: bool) -> None:
    assert gemini_reads_images(model_id) is expected


def test_a_chat_model_says_it_chats_and_what_else_it_does() -> None:
    assert chat_capabilities(reads_images=False) == [ModelCapability.CHAT]
    assert chat_capabilities(reads_images=True, draws=True) == [
        ModelCapability.CHAT,
        ModelCapability.IMAGE_UNDERSTANDING,
        ModelCapability.IMAGE_GENERATION,
    ]


@pytest.mark.parametrize("slug", ["gpt-5.4", "gpt-6-astra", "a-model-released-next-year"])
def test_every_chatgpt_model_draws_because_it_hosts_the_image_tool(slug: str) -> None:
    assert openai_model(slug).can(ModelCapability.CHAT, ModelCapability.IMAGE_GENERATION)


def test_an_openai_api_key_draws_with_the_image_models_not_its_chat_models(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "openai_models", ["gpt-5.5"])
    monkeypatch.setattr(settings, "openai_api_image_models", ["gpt-image-2"])
    broken = ProviderSettings(account_id="acct", provider_name="OpenAIAPI", encrypted_credentials="not-encrypted")

    chat, drawing = OpenAIAPICatalog().list_models(broken)  # the listing fails, so the configured models are offered

    assert chat.can(ModelCapability.CHAT) and not chat.can(ModelCapability.IMAGE_GENERATION)
    assert drawing.can(ModelCapability.IMAGE_GENERATION) and not drawing.can(ModelCapability.CHAT)


def test_ollama_asks_each_model_once_and_reads_vision(monkeypatch: pytest.MonkeyPatch) -> None:
    ollama_catalog._shown_cache.clear()
    calls: list[str] = []

    def fake_post(url: str, json: dict, **_: object) -> httpx.Response:
        calls.append(json["model"])
        reply = {"capabilities": ["completion", "vision"] if json["model"] == "llava" else ["completion"]}
        return httpx.Response(200, json=reply, request=httpx.Request("POST", url))

    monkeypatch.setattr(ollama_catalog.httpx, "post", fake_post)
    connection = OllamaConnection(base_url="http://ollama.test:11434")

    assert ollama_catalog.show_model(connection, "llava").reads_images is True
    assert ollama_catalog.show_model(connection, "llama3").reads_images is False
    assert ollama_catalog.show_model(connection, "llava").reads_images is True
    assert calls == ["llava", "llama3"]


def test_ollama_that_cannot_answer_is_not_vision(monkeypatch: pytest.MonkeyPatch) -> None:
    ollama_catalog._shown_cache.clear()

    def failing_post(*_: object, **__: object) -> httpx.Response:
        raise httpx.ConnectError("down")

    monkeypatch.setattr(ollama_catalog.httpx, "post", failing_post)

    assert ollama_catalog.show_model(OllamaConnection(base_url="http://down.test"), "llava") == ollama_catalog.ShownModel()


def test_codex_offers_the_listed_efforts_the_api_takes() -> None:
    entry = {"supported_reasoning_levels": [{"effort": "low"}, {"effort": "max"}, {"effort": "ultra"}]}

    assert codex_reasoning_efforts(entry) == ["low", "max"]
    assert codex_reasoning_efforts({}) == []


def test_anthropic_offers_the_efforts_it_reports_as_supported() -> None:
    effort = {"supported": True, "low": {"supported": True}, "high": {"supported": True}, "max": {"supported": False}, "xhigh": None}

    assert anthropic_reasoning_efforts(SimpleNamespace(capabilities={"effort": effort})) == ["low", "high"]
    assert anthropic_reasoning_efforts(SimpleNamespace(capabilities=None)) == []


@pytest.mark.parametrize(
    ("shown", "efforts"),
    [
        ({"thinking": {"values": [False, True]}}, ("none", "on")),
        ({"thinking": {"values": ["low", "high"]}}, ("low", "high")),
        ({"thinking": {"values": [False]}, "capabilities": ["thinking"]}, ()),
        ({"capabilities": ["completion", "thinking"]}, ("none", "on")),
        ({"capabilities": ["completion"]}, ()),
    ],
)
def test_ollama_offers_the_thinking_values_the_server_reports(shown, efforts, monkeypatch: pytest.MonkeyPatch) -> None:
    ollama_catalog._shown_cache.clear()
    monkeypatch.setattr(
        ollama_catalog.httpx, "post", lambda url, **_: httpx.Response(200, json=shown, request=httpx.Request("POST", url))
    )

    assert ollama_catalog.show_model(OllamaConnection(base_url="http://ollama.test"), "m").reasoning_efforts == efforts


@pytest.mark.parametrize(
    ("table", "model_id", "efforts"),
    [
        (GROK_EFFORTS, "grok-4.3", ["none", "low", "medium"]),
        (GROK_EFFORTS, "grok-3", []),
        (GEMINI_EFFORTS, "gemini-3.1-pro-preview", ["low", "medium", "high"]),
        (GEMINI_EFFORTS, "gemini-2.5-pro", []),
    ],
)
def test_a_vendor_that_lists_no_efforts_has_them_by_family(table, model_id, efforts) -> None:
    assert efforts_of_family(table, model_id) == efforts
