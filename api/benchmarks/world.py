"""The fake systems an agent works on: tools over in-memory state, with every call recorded."""

import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any


class ToolError(Exception):
    """A tool that failed, reported to the agent as a failed call."""


@dataclass(frozen=True)
class Tool:
    name: str
    description: str
    #: JSON schema of the arguments, as MCP lists it
    parameters: dict[str, Any]
    run: Callable[..., Any]


@dataclass(frozen=True)
class ToolCall:
    name: str
    arguments: dict[str, Any]
    failed: bool


class World:
    """One trial's tools. The log is the ground truth for what the agent did, whatever it says it did."""

    def __init__(self, tools: list[Tool]) -> None:
        self.tools = {tool.name: tool for tool in tools}
        self.calls: list[ToolCall] = []

    def call(self, name: str, arguments: dict[str, Any]) -> tuple[str, bool]:
        """(what the agent is told, whether the call failed)."""
        try:
            if name not in self.tools:
                raise ToolError(f"There is no tool called {name}")
            text, failed = json.dumps(self.tools[name].run(**arguments)), False
        except ToolError as error:
            text, failed = str(error), True
        except TypeError as error:
            text, failed = f"Wrong arguments for {name}: {error}", True
        self.calls.append(ToolCall(name, arguments, failed))
        return text, failed
