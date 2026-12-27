"""The benchmark's tasks can be solved, its scoring rejects bad work, and the app's MCP client can use its tools."""

import json

import httpx
import pytest

from benchmarks.mcp_server import mcp_app
from benchmarks.tasks import SUITE, Call, Reply, Scenario, Solution, Task
from src.connectors.mcp.client import StreamableHTTPMCPClient
from src.connectors.mcp.models import MCPAuthType, MCPCatalogTool, MCPConnection


def solve(scenario: Scenario) -> list[str]:
    """Run the reference solution straight against the world; returns the reply to each turn."""
    solution = scenario.solve()
    replies: list[str] = []
    result: str | None = None
    for action in iter(lambda: _next(solution, result), None):
        if isinstance(action, Reply):
            replies.append(action.text)
            result = None
        else:
            text, failed = scenario.world.call(action.tool, action.arguments)
            result = json.dumps({"content": [{"type": "text", "text": text}], "isError": failed})
    return replies


def _next(solution: Solution, result: str | None) -> Call | Reply | None:
    try:
        return solution.send(result)
    except StopIteration:
        return None


@pytest.mark.parametrize("task", SUITE, ids=lambda task: task.name)
def test_the_reference_solution_passes(task: Task):
    scenario = task.scenario(trial=0)

    replies = solve(scenario)

    assert len(replies) == len(scenario.turns)
    assert scenario.check(replies) == []


@pytest.mark.parametrize("task", SUITE, ids=lambda task: task.name)
def test_doing_nothing_fails(task: Task):
    scenario = task.scenario(trial=0)

    assert scenario.check(["Done."] * len(scenario.turns))


def test_a_trial_is_the_same_every_time_and_differs_from_other_trials():
    task = SUITE[0]

    assert task.scenario(trial=1).turns == task.scenario(trial=1).turns
    assert task.scenario(trial=1).turns != task.scenario(trial=2).turns


def test_flagging_an_invoice_that_is_not_overdue_fails():
    scenario = next(task for task in SUITE if task.name == "invoices-12").scenario(trial=0)
    solve(scenario)
    listing = json.loads(scenario.world.call("list_invoices", {"page": 1})[0])
    for invoice_id in listing["invoice_ids"]:
        scenario.world.call("flag_invoice", {"invoice_id": invoice_id})

    assert any("aren't overdue" in problem for problem in scenario.check(["Flagged them."]))


async def test_the_apps_mcp_client_lists_and_calls_the_fake_tools():
    world = SUITE[0].scenario(trial=0).world
    client = StreamableHTTPMCPClient(transport=httpx.ASGITransport(app=mcp_app({"trial": world})))
    connection = MCPConnection(
        account_id="account", name="benchmark", server_url="http://tools/worlds/trial/mcp",
        auth_type=MCPAuthType.NONE, encrypted_auth_config="",
    )

    listed = await client.list_tools(connection, {})
    result = await client.call_tool(connection, {}, tool_name="get_record", arguments={"record_id": "none"})

    assert [tool["name"] for tool in listed["tools"]] == ["get_record", "submit_total"]
    assert not any(MCPCatalogTool.from_server(tool).destructive for tool in listed["tools"])
    assert result["isError"] is True
    assert [(call.name, call.failed) for call in world.calls] == [("get_record", True)]
