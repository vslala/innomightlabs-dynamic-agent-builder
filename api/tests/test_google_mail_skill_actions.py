from __future__ import annotations

import asyncio
import base64
import json

import httpx
import pytest

from src.skills.google_mail import actions
from src.skills.google_mail.actions import archive, batch_delete, delete, mark_read, mark_unread, read, search
from src.skills.registry import SkillRegistry
from tests.mock_data import user_id_for, account_for


class FakeResponse:
    def __init__(self, *, status_code: int = 200, json_data=None, text: str = ""):
        self.status_code = status_code
        self._json_data = json_data
        self.text = text

    @property
    def is_success(self) -> bool:
        return 200 <= self.status_code < 300

    def json(self):
        return self._json_data


class FakeAsyncClient:
    def __init__(self, responses: list[FakeResponse]):
        self._responses = responses
        self.get_calls: list[dict] = []
        self.post_calls: list[dict] = []

    async def __aenter__(self):
        return self

    async def __aexit__(self, exc_type, exc, tb):
        return None

    async def get(self, url, params=None, headers=None):
        self.get_calls.append({"url": url, "params": params, "headers": headers})
        return self._responses.pop(0)

    async def post(self, url, data=None, headers=None, json=None):
        self.post_calls.append({"url": url, "data": data, "headers": headers, "json": json})
        return self._responses.pop(0)


def _b64url(text: str) -> str:
    return base64.urlsafe_b64encode(text.encode("utf-8")).decode("ascii").rstrip("=")


def test_google_mail_read_returns_headers_and_plain_text_body(monkeypatch):
    async def fake_access_token(context):
        assert context["owner_email"] == "owner@example.com"
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(
                json_data={
                    "id": "msg-1",
                    "threadId": "thread-1",
                    "labelIds": ["INBOX", "UNREAD"],
                    "payload": {
                        "headers": [
                            {"name": "Subject", "value": "Roadmap"},
                            {"name": "From", "value": "sender@example.com"},
                            {"name": "To", "value": "owner@example.com"},
                            {"name": "Date", "value": "Wed, 06 May 2026 10:00:00 +0000"},
                        ],
                        "parts": [
                            {
                                "mimeType": "text/plain",
                                "body": {"data": _b64url("Hello from Gmail")},
                            }
                        ],
                    },
                }
            )
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=30.0: fake_client)

    result = asyncio.run(read({"message_id": "msg-1"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert "Gmail message:" in result
    assert "id=msg-1" in result
    assert "subject=Roadmap" in result
    assert "from=sender@example.com" in result
    assert "Hello from Gmail" in result
    assert fake_client.get_calls[0]["url"].endswith("/messages/msg-1")
    assert fake_client.get_calls[0]["params"] == {"format": "full"}


def test_google_mail_read_falls_back_to_html_body(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(
                json_data={
                    "id": "msg-html",
                    "payload": {
                        "headers": [{"name": "Subject", "value": "HTML"}],
                        "parts": [
                            {
                                "mimeType": "text/html",
                                "body": {"data": _b64url("<p>Hello <strong>HTML</strong></p>")},
                            }
                        ],
                    },
                }
            )
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=30.0: fake_client)

    result = asyncio.run(read({"message_id": "msg-html"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert "subject=HTML" in result
    assert "Hello" in result
    assert "HTML" in result


def test_google_mail_search_recent_20_fetches_metadata(monkeypatch):
    async def fake_access_token(context):
        assert context["owner_email"] == "owner@example.com"
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(
                json_data={
                    "messages": [{"id": "msg-1", "threadId": "thread-1"}],
                    "nextPageToken": "next-token",
                }
            ),
            FakeResponse(
                json_data={
                    "id": "msg-1",
                    "threadId": "thread-1",
                    "labelIds": ["INBOX", "UNREAD"],
                    "snippet": "Search result snippet",
                    "payload": {
                        "headers": [
                            {"name": "Subject", "value": "Roadmap"},
                            {"name": "From", "value": "sender@example.com"},
                            {"name": "To", "value": "owner@example.com"},
                            {"name": "Date", "value": "Wed, 06 May 2026 10:00:00 +0000"},
                        ]
                    },
                }
            ),
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(search({"recent_20": True}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert "Gmail search results:" in result
    assert "query=(recent messages)" in result
    assert "result_count=1" in result
    assert "next_page_token=next-token" in result
    assert "id=msg-1" in result
    assert "subject=Roadmap" in result
    assert "snippet=Search result snippet" in result
    assert fake_client.get_calls[0]["url"].endswith("/messages")
    assert fake_client.get_calls[0]["params"]["maxResults"] == 20
    assert "q" not in fake_client.get_calls[0]["params"]
    assert fake_client.get_calls[1]["url"].endswith("/messages/msg-1")
    assert fake_client.get_calls[1]["params"]["format"] == "metadata"


def test_google_mail_search_messages_alias_uses_search_handler(monkeypatch):
    async def fake_access_token(context):
        assert context["owner_email"] == "owner@example.com"
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(json_data={"messages": [{"id": "msg-1", "threadId": "thread-1"}]}),
            FakeResponse(
                json_data={
                    "id": "msg-1",
                    "threadId": "thread-1",
                    "labelIds": ["INBOX"],
                    "snippet": "Alias result snippet",
                    "payload": {
                        "headers": [
                            {"name": "Subject", "value": "Alias Result"},
                            {"name": "From", "value": "sender@example.com"},
                        ]
                    },
                }
            ),
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    registry = SkillRegistry()
    result = asyncio.run(
        registry.execute_action(
            skill_id="google_mail",
            action_name="search_messages",
            arguments={"query": "marketing", "page_size": 1},
            config={},
            context={"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"},
        )
    )

    assert "subject=Alias Result" in result
    assert fake_client.get_calls[0]["params"]["q"] == "marketing"


def test_google_mail_search_builds_rich_query_and_filters(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(json_data={"messages": [{"id": "msg-2", "threadId": "thread-2"}]}),
            FakeResponse(
                json_data={
                    "id": "msg-2",
                    "threadId": "thread-2",
                    "labelIds": ["INBOX"],
                    "payload": {
                        "headers": [
                            {"name": "Subject", "value": "Invoice May"},
                            {"name": "From", "value": "billing@example.com"},
                            {"name": "Date", "value": "Wed, 06 May 2026 09:00:00 +0000"},
                        ]
                    },
                }
            ),
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(
        search(
            {
                "query": "invoice",
                "page_size": 100,
                "page_token": "page-2",
                "start_date": "2026-05-01",
                "end_date": "2026/05/07",
                "from_email": "billing@example.com",
                "to_email": "owner@example.com",
                "subject": "May invoice",
                "label_ids": ["INBOX"],
                "category": "primary",
                "has_attachment": True,
                "is_unread": True,
                "include_spam_trash": True,
            },
            {},
            {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"},
        )
    )

    params = fake_client.get_calls[0]["params"]
    assert params["maxResults"] == 50
    assert params["pageToken"] == "page-2"
    assert params["labelIds"] == ["INBOX"]
    assert params["includeSpamTrash"] is True
    assert "invoice" in params["q"]
    assert "after:2026/05/01" in params["q"]
    assert "before:2026/05/07" in params["q"]
    assert 'from:"billing@example.com"' in params["q"]
    assert 'to:"owner@example.com"' in params["q"]
    assert 'subject:"May invoice"' in params["q"]
    assert "category:primary" in params["q"]
    assert "has:attachment" in params["q"]
    assert "is:unread" in params["q"]
    assert "Invoice May" in result


def test_google_mail_search_returns_empty_message(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(json_data={"messages": []})])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(search({"query": "missing"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert result == "No Gmail messages found for query: missing"


def test_google_mail_delete_moves_message_to_trash(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(json_data={"id": "msg-1"})])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(delete({"message_id": "msg-1"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert result == "Moved Gmail message to trash: [msg-1]"
    assert fake_client.post_calls[0]["url"].endswith("/messages/msg-1/trash")


def test_google_mail_batch_delete_moves_messages_to_trash_in_chunks(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient(
        [
            FakeResponse(json_data={}),
            FakeResponse(json_data={}),
        ]
    )

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=30.0: fake_client)

    result = asyncio.run(
        batch_delete(
            {"message_ids": ["msg-1", "msg-2", "msg-1", " msg-3 "], "chunk_size": 2},
            {},
            {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"},
        )
    )

    assert result == "Moved 3 Gmail message(s) to trash in 2 batch request(s). duplicate_ids_ignored=1"
    assert fake_client.post_calls[0]["url"].endswith("/messages/batchModify")
    assert fake_client.post_calls[0]["json"] == {
        "ids": ["msg-1", "msg-2"],
        "addLabelIds": ["TRASH"],
        "removeLabelIds": ["INBOX"],
    }
    assert fake_client.post_calls[1]["json"] == {
        "ids": ["msg-3"],
        "addLabelIds": ["TRASH"],
        "removeLabelIds": ["INBOX"],
    }


def test_google_mail_batch_delete_rejects_empty_message_ids():
    with pytest.raises(ValueError, match="message_ids"):
        asyncio.run(batch_delete({"message_ids": []}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))


def test_google_mail_batch_delete_reports_api_failure(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(status_code=403, text="forbidden")])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=30.0: fake_client)

    with pytest.raises(RuntimeError, match="Gmail batch trash request failed \\(403\\): forbidden"):
        asyncio.run(batch_delete({"message_ids": ["msg-1"]}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))


def test_google_mail_archive_removes_inbox_label(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(json_data={"id": "msg-1"})])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(archive({"message_id": "msg-1"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert result == "Archived Gmail message: [msg-1]"
    assert fake_client.post_calls[0]["url"].endswith("/messages/msg-1/modify")
    assert fake_client.post_calls[0]["json"] == {"addLabelIds": [], "removeLabelIds": ["INBOX"]}


def test_google_mail_mark_read_removes_unread_label(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(json_data={"id": "msg-1"})])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(mark_read({"message_id": "msg-1"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert result == "Marked Gmail message as read: [msg-1]"
    assert fake_client.post_calls[0]["json"] == {"addLabelIds": [], "removeLabelIds": ["UNREAD"]}


def test_google_mail_mark_unread_adds_unread_label(monkeypatch):
    async def fake_access_token(context):
        del context
        return "token"

    fake_client = FakeAsyncClient([FakeResponse(json_data={"id": "msg-1"})])

    monkeypatch.setattr("src.skills.google_mail.actions._get_access_token", fake_access_token)
    monkeypatch.setattr("src.skills.google_mail.actions.httpx.AsyncClient", lambda timeout=20.0: fake_client)

    result = asyncio.run(mark_unread({"message_id": "msg-1"}, {}, {"account_id": account_for("owner@example.com"), "owner_id": user_id_for("owner@example.com"), "owner_email": "owner@example.com"}))

    assert result == "Marked Gmail message as unread: [msg-1]"
    assert fake_client.post_calls[0]["json"] == {"addLabelIds": ["UNREAD"], "removeLabelIds": []}


@pytest.fixture
def gmail(monkeypatch):
    calls: list[httpx.Request] = []
    responses: list[httpx.Response] = []

    def handle(request: httpx.Request) -> httpx.Response:
        calls.append(request)
        return responses.pop(0) if responses else httpx.Response(200, json={})

    async def token(context, *, for_mail=True):
        return "access-token"

    client_class = httpx.AsyncClient
    monkeypatch.setattr(actions, "_get_access_token", token)
    monkeypatch.setattr(
        actions.httpx, "AsyncClient",
        lambda timeout: client_class(timeout=timeout, transport=httpx.MockTransport(handle)),
    )
    return calls, responses


def test_the_skill_offers_mail_and_label_actions():
    skill = SkillRegistry().get("google_mail")
    assert skill is not None
    names = {action.name for action in skill.manifest.actions}
    assert {"search", "read", "delete", "archive", "create_draft", "send", "send_draft"} <= names
    assert {"list_labels", "get_label", "create_label", "rename_label", "delete_label"} <= names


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
