"""A stand-in model that speaks Ollama's API and follows a task's reference solution.

It costs nothing, so the whole path (API, agent loop, MCP, scoring) can be run and tested at will. It also reports
the size of what it was sent as its prompt tokens, so a run shows how much context each task carries.
"""

import json
import re
from collections.abc import Callable
from typing import Any

from fastapi import FastAPI, HTTPException
from fastapi.responses import PlainTextResponse

from benchmarks.tasks import Call, Reply, Solution

MODEL_NAME = "scripted"
CHARS_PER_TOKEN = 4


class ScriptedModel:
    """One trial's model. The first thing it needs is the id of the connection its tools are on."""

    def __init__(self, solve: Callable[[], Solution]) -> None:
        self._solution = solve()
        self._started = False
        self._mcp_id: str | None = None

    def answer(self, messages: list[dict[str, Any]]) -> dict[str, Any]:
        """The assistant message that follows these ones."""
        result = _latest_tool_result(messages)
        if self._mcp_id is None:
            found = re.search(r'"mcp_id":\s*"([^"]+)"', result or "")
            if not found:
                return _tool_call("list_mcp_tools", {})
            self._mcp_id, result = found.group(1), None
        try:
            action = self._solution.send(result if self._started else None)
        except StopIteration:
            return {"role": "assistant", "content": "Done."}
        self._started = True
        if isinstance(action, Reply):
            return {"role": "assistant", "content": action.text}
        return self._mcp_call(action)

    def _mcp_call(self, call: Call) -> dict[str, Any]:
        return _tool_call("call_mcp_tool", {"mcp_id": self._mcp_id, "tool_name": call.tool, "arguments": call.arguments})


def _tool_call(name: str, arguments: dict[str, Any]) -> dict[str, Any]:
    return {"role": "assistant", "content": "", "tool_calls": [{"function": {"name": name, "arguments": arguments}}]}


def _latest_tool_result(messages: list[dict[str, Any]]) -> str | None:
    """What the last tool returned, if the model hasn't answered it yet."""
    for message in reversed(messages):
        if message["role"] == "assistant":
            return None
        if message["role"] == "tool":
            return str(message["content"])
    return None


def model_app(models: dict[str, ScriptedModel]) -> FastAPI:
    """`/worlds/{key}` is an Ollama endpoint for each model, which may be added while the server runs."""
    app = FastAPI()

    @app.get("/worlds/{key}/api/tags")
    async def tags(key: str) -> dict[str, Any]:
        return {"models": [{"name": MODEL_NAME}]}

    @app.post("/worlds/{key}/api/show")
    async def show(key: str) -> dict[str, Any]:
        return {"capabilities": ["tools"]}

    @app.post("/worlds/{key}/api/chat")
    async def chat(key: str, body: dict[str, Any]) -> PlainTextResponse:
        model = models.get(key)
        if model is None:
            raise HTTPException(status_code=404)
        # A call without tools is a side job (a summary, say), not the next step of the task
        message = model.answer(body["messages"]) if body.get("tools") else {"role": "assistant", "content": "Done."}
        chunk = {
            "message": message,
            "done": True,
            "done_reason": "stop",
            "prompt_eval_count": len(json.dumps(body)) // CHARS_PER_TOKEN,
            "eval_count": len(json.dumps(message)) // CHARS_PER_TOKEN,
        }
        return PlainTextResponse(json.dumps(chunk) + "\n", media_type="application/x-ndjson")

    return app
