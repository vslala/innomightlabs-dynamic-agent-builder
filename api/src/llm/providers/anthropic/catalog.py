"""The models an Anthropic API key can use."""

from __future__ import annotations

from typing import Any

import anthropic

from src.llm.models import ModelInfo, chat_capabilities
from src.llm.providers.provider import stored_credentials
from src.settings.models import ProviderSettings


#: The levels `capabilities.effort` can report, weakest first.
REASONING_EFFORTS = ("low", "medium", "high", "xhigh", "max")


class AnthropicCatalog:
    def list_models(self, provider_settings: ProviderSettings) -> list[ModelInfo]:
        client = anthropic.Anthropic(api_key=stored_credentials(provider_settings)["api_key"])
        return [
            ModelInfo(
                model_id=model.id,
                model_name=model.id,
                display_name=f"[Anthropic] {model.display_name}",
                provider="anthropic",
                capabilities=chat_capabilities(reads_images=reads_images(model)),
                reasoning_efforts=reasoning_efforts(model),
            )
            for model in client.models.list()
        ]


def reads_images(model: Any) -> bool:
    """`GET /v1/models` reports `capabilities.image_input.supported`; it can be missing, and then every Claude 3+ model
    reads."""
    supported = _capability(model, "image_input").get("supported")
    return bool(supported) if supported is not None else str(model.id).startswith("claude-")


def reasoning_efforts(model: Any) -> list[str]:
    """`capabilities.effort` says per level whether the model takes it."""
    levels = _capability(model, "effort")
    return [level for level in REASONING_EFFORTS if (levels.get(level) or {}).get("supported")]


def _capability(model: Any, name: str) -> dict[str, Any]:
    """This SDK version has no type for `capabilities`, so it arrives as the JSON's own dicts."""
    return (getattr(model, "capabilities", None) or {}).get(name) or {}
