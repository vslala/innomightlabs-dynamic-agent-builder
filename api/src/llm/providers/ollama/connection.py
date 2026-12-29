"""Connection details for a user-supplied Ollama endpoint.

Ollama is self-hosted, so unlike the hosted providers there is no fixed base
URL: each user configures their own `endpoint_url`, optionally behind a proxy
that requires a bearer token. Both the chat provider and model discovery need
the same parsing, validation, and header building, so it lives here.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse

from src.crypto import decrypt
from src.settings.models import ProviderSettings

#: Model discovery runs inside a form-rendering request, so it uses a short
#: timeout rather than the long one a streaming completion needs.
DISCOVERY_TIMEOUT_SECONDS = 10.0

ALLOWED_SCHEMES = ("http", "https")


@dataclass(frozen=True)
class OllamaConnection:
    """A validated Ollama endpoint plus its optional bearer credentials."""

    base_url: str
    api_key: str | None = None

    @classmethod
    def from_credentials(cls, credentials: Mapping[str, Any]) -> "OllamaConnection":
        """Build a connection from a decrypted provider-credentials dict."""
        endpoint_url = _clean_str(credentials.get("endpoint_url"))
        if not endpoint_url:
            raise ValueError("Missing required credential: 'endpoint_url'")

        parsed = urlparse(endpoint_url)
        if parsed.scheme not in ALLOWED_SCHEMES or not parsed.netloc:
            raise ValueError(
                "Ollama 'endpoint_url' must be an absolute http(s) URL, "
                f"for example http://localhost:11434 (received: {endpoint_url!r})"
            )

        return cls(base_url=endpoint_url.rstrip("/"), api_key=_clean_str(credentials.get("api_key")))

    @classmethod
    def from_provider_settings(cls, provider_settings: ProviderSettings) -> "OllamaConnection":
        """Build a connection by decrypting stored provider settings."""
        credentials = json.loads(decrypt(provider_settings.encrypted_credentials))
        if not isinstance(credentials, dict):
            raise ValueError("Ollama credentials must be a JSON object")
        return cls.from_credentials(credentials)

    @property
    def headers(self) -> dict[str, str]:
        """Request headers, carrying bearer auth only when a token is configured."""
        headers = {"Content-Type": "application/json"}
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        return headers


def _clean_str(value: Any) -> str | None:
    return value.strip() or None if isinstance(value, str) else None


#: Ollama's `think` is a boolean for a model that only switches thinking on or off, and a level name for the rest.
_SWITCHES: dict[str, bool] = {"none": False, "on": True}


def think_value(reasoning_effort: str) -> bool | str:
    """The `think` to send for an agent's chosen effort."""
    return _SWITCHES.get(reasoning_effort, reasoning_effort)


def reasoning_effort_of(think: object) -> str:
    """The effort that stands for one of a model's `think` values."""
    return next((effort for effort, switch in _SWITCHES.items() if think is switch), str(think))
