"""One trial's own user, agent and conversation, driven through the routes the dashboard uses.

Only public routes, so the same client works against older versions of the code.
"""

import json
import secrets
import time
from dataclasses import dataclass, field
from typing import Any

import httpx

ARCHITECTURE = "krishna-memgpt"
PERSONA = "You are a careful assistant. Finish the whole job before you answer."


@dataclass(frozen=True)
class ModelChoice:
    provider: str
    model: str
    credentials: dict[str, str]
    #: An OAuth token, for a provider that is signed in to instead of filled in as a form
    signed_in: bool = False
    #: None leaves the model's default, and sends nothing an older version of the API wouldn't know
    reasoning_effort: str | None = None


@dataclass
class TurnOutcome:
    reply: str = ""
    errors: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class Usage:
    model_calls: int = 0
    prompt_tokens: int = 0
    completion_tokens: int = 0
    cache_read_tokens: int = 0


class TrialClient:
    def __init__(self, http: httpx.Client, agent_id: str, conversation_id: str) -> None:
        self.http = http
        self.agent_id = agent_id
        self.conversation_id = conversation_id

    @classmethod
    def set_up(cls, base_url: str, model: ModelChoice, tools_url: str) -> "TrialClient":
        """A new user each time: nothing one trial remembers or spends can reach another."""
        http = httpx.Client(base_url=base_url, timeout=60)
        signup = {"username": f"bench-{secrets.token_hex(6)}", "password": secrets.token_hex(12)}
        token = _post(http, "/auth/local/signup", signup)["token"]
        http.headers["Authorization"] = f"Bearer {token}"
        settings_path = "/benchmark/sign-in" if model.signed_in else "/settings/providers"
        _post(http, f"{settings_path}/{model.provider}", model.credentials)
        agent_id = _post(http, "/agents", {
            "agent_name": "Benchmark",
            "agent_architecture": ARCHITECTURE,
            "agent_provider": model.provider,
            "agent_model": model.model,
            "agent_persona": PERSONA,
            **({"agent_reasoning_effort": model.reasoning_effort} if model.reasoning_effort else {}),
        })["agent_id"]
        mcp_id = _post(http, "/connectors/mcp", {"name": "Records", "server_url": tools_url, "auth_type": "none"})["mcp_id"]
        http.put(f"/agents/{agent_id}/mcp-connections/{mcp_id}", json={"enabled": True}).raise_for_status()
        conversation = _post(http, "/conversations/", {"title": "Benchmark", "agent_id": agent_id})
        return cls(http, agent_id, conversation["conversation_id"])

    def say(self, content: str, timeout_seconds: float) -> TurnOutcome:
        """Send a message and wait for the turn to end. A turn that runs too long is stopped."""
        deadline = time.monotonic() + timeout_seconds
        outcome = TurnOutcome()
        path = f"/agents/{self.agent_id}/{self.conversation_id}"
        timeout = httpx.Timeout(60, read=timeout_seconds)
        with self.http.stream("POST", f"{path}/send-message", json={"content": content}, timeout=timeout) as response:
            if response.is_error:
                response.read()
                raise RuntimeError(f"send-message answered {response.status_code}: {response.text[:500]}")
            for line in response.iter_lines():
                if time.monotonic() > deadline:
                    self.http.post(f"{path}/turns/{response.headers['X-Turn-Id']}/stop")
                    raise TimeoutError(f"The turn ran longer than {timeout_seconds:.0f}s")
                if not line.startswith("data: "):
                    continue
                event = json.loads(line.removeprefix("data: "))
                if event["event_type"] == "AGENT_RESPONSE_TO_USER":
                    outcome.reply += event["content"]
                elif event["event_type"] == "ERROR":
                    outcome.errors.append(event["content"])
        return outcome

    def usage(self) -> Usage:
        response = self.http.get(f"/analytics/agents/{self.agent_id}/token-usage", params={"period": "day"})
        response.raise_for_status()
        series = response.json()["series"]
        return Usage(
            model_calls=sum(point["call_count"] for point in series),
            prompt_tokens=sum(point["prompt_tokens"] for point in series),
            completion_tokens=sum(point["completion_tokens"] for point in series),
            cache_read_tokens=sum(point.get("cache_read_tokens", 0) for point in series),
        )

    def close(self) -> None:
        self.http.close()


def _post(http: httpx.Client, path: str, body: dict[str, Any]) -> dict[str, Any]:
    response = http.post(path, json=body)
    if response.is_error:
        raise RuntimeError(f"POST {path} answered {response.status_code}: {response.text[:500]}")
    result: dict[str, Any] = response.json()
    return result
