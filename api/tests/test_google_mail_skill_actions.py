"""The Gmail sign-in skill, which the `gmail.labels` scope limits to labels."""

from __future__ import annotations

import json

import httpx
import pytest

from src.skills.google_mail import actions
from src.skills.registry import SkillRegistry


@pytest.fixture
def gmail(monkeypatch):
    calls: list[httpx.Request] = []
    responses: list[httpx.Response] = []

    def handle(request: httpx.Request) -> httpx.Response:
        calls.append(request)
        return responses.pop(0) if responses else httpx.Response(200, json={})

    async def token(context):
        return "access-token"

    client_class = httpx.AsyncClient
    monkeypatch.setattr(actions, "_get_access_token", token)
    monkeypatch.setattr(
        actions.httpx, "AsyncClient",
        lambda timeout: client_class(timeout=timeout, transport=httpx.MockTransport(handle)),
    )
    return calls, responses


def test_the_skill_offers_label_actions_only():
    skill = SkillRegistry().get("google_mail")
    assert skill is not None
    assert [action.name for action in skill.manifest.actions] == [
        "list_labels", "get_label", "create_label", "rename_label", "delete_label",
    ]


async def test_list_and_count_labels(gmail):
    calls, responses = gmail
    responses.append(httpx.Response(200, json={"labels": [{"id": "Label_1", "name": "Invoices", "type": "user"}]}))
    responses.append(httpx.Response(200, json={"name": "INBOX", "messagesTotal": 12, "messagesUnread": 3}))

    assert "id=Label_1 | name=Invoices | type=user" in await actions.list_labels({}, {}, {})
    counts = await actions.get_label({"label_id": "INBOX"}, {}, {})

    assert "messagesTotal=12" in counts and "messagesUnread=3" in counts
    assert [str(call.url).split("/users/me/")[1] for call in calls] == ["labels", "labels/INBOX"]
    assert calls[0].headers["authorization"] == "Bearer access-token"


async def test_create_rename_and_delete_a_label(gmail):
    calls, responses = gmail
    responses.append(httpx.Response(200, json={"id": "Label_2", "name": "Receipts"}))
    responses.append(httpx.Response(200, json={}))
    responses.append(httpx.Response(204))

    assert "id=Label_2" in await actions.create_label({"name": "Receipts"}, {}, {})
    await actions.rename_label({"label_id": "Label_2", "name": "Bills"}, {}, {})
    await actions.delete_label({"label_id": "Label_2"}, {}, {})

    assert [call.method for call in calls] == ["POST", "PATCH", "DELETE"]
    assert json.loads(calls[1].content) == {"name": "Bills"}


async def test_a_label_id_cannot_reach_another_gmail_route(gmail):
    calls, _ = gmail
    await actions.delete_label({"label_id": "../messages/1"}, {}, {})
    assert calls[0].url.raw_path.endswith(b"/labels/..%2Fmessages%2F1")


async def test_a_google_error_is_reported_by_status_only(gmail):
    _, responses = gmail
    responses.append(httpx.Response(403, json={"error": {"message": "private@example.com"}}))
    with pytest.raises(RuntimeError) as error:
        await actions.list_labels({}, {}, {})
    assert "403" in str(error.value) and "private@example.com" not in str(error.value)
