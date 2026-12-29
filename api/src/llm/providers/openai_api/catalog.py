"""The chat models an OpenAI API key can use, newest first.

`GET /v1/models` returns every model the key can reach, embeddings and speech included, with no capability field, so
chat models are picked by name. When the list can't be read the configured `OPENAI_MODELS` are offered instead, so
the picker is never empty.
"""

from __future__ import annotations

import logging
import re

import httpx

from src.config import settings
from src.llm.models import ModelCapability, ModelInfo, chat_capabilities
from src.llm.providers.openai_api.chat import OPENAI_API_BASE_URL
from src.llm.providers.provider import stored_credentials
from src.settings.models import ProviderSettings

log = logging.getLogger(__name__)

CATALOG_TIMEOUT_SECONDS = 10

#: Fragments of the model ids `GET /v1/models` lists that cannot hold an agent's chat: the Responses
#: API refuses audio, realtime, image, embedding, search and most codex models, and `-pro` models
#: think for minutes, past the stream timeout. Checked against the live API on 2026-10-10.
NON_CHAT_MARKERS = (
    "audio", "realtime", "transcribe", "tts", "image", "search", "embedding", "moderation",
    "instruct", "codex", "chat-latest", "live", "-pro",
)
#: The dedicated image models `/v1/models` lists, by family: `/v1/images/generations` draws with them. DALL·E is left
#: out: it answers in another shape (`response_format`, no `output_format`). Checked against the docs on 2026-11-12.
IMAGE_MODEL_PREFIXES = ("gpt-image-", "chatgpt-image-")
#: Legacy models a funded account lists but the Responses API answers with `model_not_found`.
REFUSED_MODELS = frozenset({"gpt-4", "gpt-4-turbo"})
#: A chat family (`gpt-5.5`, `o4-mini`), not a dated snapshot of one (`gpt-4o-2024-08-06`, `gpt-3.5-turbo-0125`).
CHAT_MODEL = re.compile(r"^(gpt-|o\d)(?!.*-\d{4}(-\d{2}-\d{2})?$)")

_TO_XHIGH = ("none", "low", "medium", "high", "xhigh")
_TO_MAX = (*_TO_XHIGH, "max")
_ALWAYS_REASONS = ("low", "medium", "high", "xhigh", "max")
#: `/v1/models` doesn't say, so this is each model page's `reasoning.effort` list, checked on 2026-12-29. Exact ids: a
#: model not here offers no choice and runs at its own default.
REASONING_EFFORTS: dict[str, tuple[str, ...]] = {
    "gpt-5": ("minimal", "low", "medium", "high"),
    "gpt-5.1": ("none", "low", "medium", "high"),
    **dict.fromkeys(("gpt-5.2", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano"), _TO_XHIGH),
    "gpt-5.5": _TO_XHIGH,
    **dict.fromkeys(("gpt-5.6", "gpt-5.6-luna", "gpt-5.6-sol", "gpt-5.6-terra"), _TO_MAX),
    **dict.fromkeys(("gpt-6-luna", "gpt-6-sol", "gpt-6.1-terra"), _TO_MAX),
    **dict.fromkeys(("gpt-6-astra", "gpt-6.1-sol", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.3-astra"), _ALWAYS_REASONS),
}


class OpenAIAPICatalog:
    def list_models(self, provider_settings: ProviderSettings) -> list[ModelInfo]:
        try:
            response = httpx.get(
                f"{OPENAI_API_BASE_URL}/models",
                headers={
                    "Authorization": f"Bearer {stored_credentials(provider_settings)['api_key']}",
                    "Accept": "application/json",
                },
                timeout=CATALOG_TIMEOUT_SECONDS,
            )
            response.raise_for_status()
            entries = response.json().get("data")
            if not isinstance(entries, list):
                raise ValueError("OpenAI /v1/models returned an unexpected payload shape")
        except Exception as e:
            log.warning("Falling back to configured OpenAI API models: %s", e)
            entries = []

        chat = [str(entry["id"]) for entry in _newest_first(entries) if is_chat_model(entry)]
        drawing = [str(entry["id"]) for entry in _newest_first(entries) if is_image_model(entry)]
        return [
            *(
                _model(slug, chat_capabilities(reads_images=reads_images(slug)))
                for slug in chat or [slug.strip() for slug in settings.openai_models if slug.strip()]
            ),
            *(
                _model(slug, [ModelCapability.IMAGE_GENERATION])
                for slug in drawing or [slug.strip() for slug in settings.openai_api_image_models if slug.strip()]
            ),
        ]


def is_image_model(entry: object) -> bool:
    model_id = entry.get("id") if isinstance(entry, dict) else None
    return isinstance(model_id, str) and model_id.startswith(IMAGE_MODEL_PREFIXES)


def is_chat_model(entry: object) -> bool:
    model_id = entry.get("id") if isinstance(entry, dict) else None
    return (
        isinstance(model_id, str)
        and bool(CHAT_MODEL.match(model_id))
        and model_id not in REFUSED_MODELS
        and not any(marker in model_id for marker in NON_CHAT_MARKERS)
    )


def reads_images(model_id: str) -> bool:
    """`/v1/models` has no modality field, so the vision families are matched by prefix (settings)."""
    return model_id.startswith(tuple(settings.openai_api_vision_model_prefixes))


def _newest_first(entries: list) -> list[dict]:
    listed = [entry for entry in entries if isinstance(entry, dict)]
    return sorted(listed, key=lambda entry: entry["created"] if isinstance(entry.get("created"), int) else 0, reverse=True)


def _model(slug: str, capabilities: list[ModelCapability]) -> ModelInfo:
    return ModelInfo(
        model_id=slug,
        model_name=slug,
        display_name=f"[OpenAI API] {slug}",
        provider="openai_api",
        capabilities=capabilities,
        reasoning_efforts=list(REASONING_EFFORTS.get(slug, ())),
    )
