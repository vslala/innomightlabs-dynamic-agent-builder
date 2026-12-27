"""The worlds served as MCP servers over Streamable HTTP: one server, a path per trial."""

from typing import Any

from fastapi import FastAPI, HTTPException, Response

from benchmarks.world import World

PROTOCOL_VERSION = "2025-06-18"
#: Without this the API assumes a tool is destructive and stops the turn to ask before calling it
SAFE = {"destructiveHint": False}


def mcp_app(worlds: dict[str, World]) -> FastAPI:
    """`/worlds/{key}/mcp` for each world, which may be added while the server runs."""
    app = FastAPI()

    @app.post("/worlds/{key}/mcp", response_model=None)
    async def rpc(key: str, message: dict[str, Any]) -> dict[str, Any] | Response:
        world = worlds.get(key)
        if world is None:
            raise HTTPException(status_code=404)
        if "id" not in message:  # a notification
            return Response(status_code=202)
        return {"jsonrpc": "2.0", "id": message["id"], "result": _result(world, message)}

    return app


def _result(world: World, message: dict[str, Any]) -> dict[str, Any]:
    method, params = message.get("method"), message.get("params") or {}
    if method == "initialize":
        return {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "benchmark", "version": "1"},
        }
    if method == "tools/list":
        return {
            "tools": [
                {"name": tool.name, "description": tool.description, "inputSchema": tool.parameters, "annotations": SAFE}
                for tool in world.tools.values()
            ]
        }
    text, failed = world.call(str(params.get("name")), params.get("arguments") or {})
    return {"content": [{"type": "text", "text": text}], "isError": failed}
