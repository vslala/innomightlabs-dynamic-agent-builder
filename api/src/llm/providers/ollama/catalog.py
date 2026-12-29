"""The models pulled on an account's own Ollama host (`GET /api/tags`)."""

from __future__ import annotations

import logging
import time
from collections.abc import Mapping
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Any

import httpx

from src.llm.models import ModelInfo, chat_capabilities
from src.llm.providers.ollama.connection import DISCOVERY_TIMEOUT_SECONDS, OllamaConnection, reasoning_effort_of
from src.settings.models import ProviderSettings

log = logging.getLogger(__name__)

#: How long one model's `/api/show` answer is reused: pulling a model is rare, and it is one call each.
CAPABILITY_TTL_SECONDS = 3600
#: Models asked about at once, so a long `/api/tags` list doesn't stall the settings form.
SHOW_CONCURRENCY = 4



@dataclass(frozen=True)
class ShownModel:
    """What `/api/show` says about a model."""

    reads_images: bool = False
    reasoning_efforts: tuple[str, ...] = ()


#: (endpoint, tag) -> (expires at, what it said)
_shown_cache: dict[tuple[str, str], tuple[float, ShownModel]] = {}


class OllamaCatalog:
    def list_models(self, provider_settings: ProviderSettings) -> list[ModelInfo]:
        """No fallback list: which models exist depends entirely on what the user has pulled, so an unreachable
        endpoint yields no models rather than tags that would fail at call time."""
        try:
            connection = OllamaConnection.from_provider_settings(provider_settings)
            response = httpx.get(
                f"{connection.base_url}/api/tags", headers=connection.headers, timeout=DISCOVERY_TIMEOUT_SECONDS
            )
            response.raise_for_status()
            models = response.json().get("models")
        except Exception as e:
            log.error("Error fetching Ollama models: %s", e, exc_info=True)
            return []

        if not isinstance(models, list):
            log.error("Ollama /api/tags returned an unexpected payload shape")
            return []

        tags = [tag for tag in (_tag(model) for model in models) if tag]
        shown = show_models(connection, tags)
        return [
            ModelInfo(
                model_id=tag,
                model_name=tag,
                display_name=f"[Ollama] {tag}",
                provider="ollama",
                capabilities=chat_capabilities(reads_images=shown[tag].reads_images),
                reasoning_efforts=list(shown[tag].reasoning_efforts),
            )
            for tag in tags
        ]


def _tag(model: object) -> str | None:
    name = model.get("name") if isinstance(model, dict) else None
    return name.strip() or None if isinstance(name, str) else None


def show_models(connection: OllamaConnection, tags: list[str]) -> dict[str, ShownModel]:
    with ThreadPoolExecutor(max_workers=SHOW_CONCURRENCY) as pool:
        return dict(zip(tags, pool.map(lambda tag: show_model(connection, tag), tags), strict=True))


def show_model(connection: OllamaConnection, tag: str) -> ShownModel:
    """`POST /api/show` lists a model's `capabilities`, which include `vision` for image models, and its `thinking`
    controls."""
    key = (connection.base_url, tag)
    cached = _shown_cache.get(key)
    if cached and cached[0] > time.monotonic():
        return cached[1]
    try:
        response = httpx.post(
            f"{connection.base_url}/api/show",
            json={"model": tag},
            headers=connection.headers,
            timeout=DISCOVERY_TIMEOUT_SECONDS,
        )
        response.raise_for_status()
        payload = response.json()
        shown = ShownModel("vision" in (payload.get("capabilities") or []), _reasoning_efforts(payload))
    except Exception as exc:
        # Not cached: a model that failed to answer may answer next time.
        log.warning("Could not read Ollama capabilities for %s: %s", tag, exc)
        return ShownModel()
    _shown_cache[key] = (time.monotonic() + CAPABILITY_TTL_SECONDS, shown)
    return shown


def _reasoning_efforts(payload: Mapping[str, Any]) -> tuple[str, ...]:
    """`thinking.values` are the `think` values the model takes; `[false]` means it doesn't think. An older server
    names only the `thinking` capability, and every thinking model can be switched."""
    thinking = payload.get("thinking")
    if isinstance(thinking, Mapping):
        values = thinking.get("values") or []
        return () if values == [False] else tuple(reasoning_effort_of(value) for value in values)
    return ("none", "on") if "thinking" in (payload.get("capabilities") or []) else ()
