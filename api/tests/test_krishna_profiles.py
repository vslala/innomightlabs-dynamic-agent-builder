"""`krishna-mini` shares the full architecture, so what keeps it to plain conversation is its profile: nothing is
loaded for it, the model is offered no tool beyond reading attached files, and a tool call it makes up does not run."""

from types import SimpleNamespace

import pytest

from src.agents.architectures import get_agent_architecture
from src.agents.models import Agent
from src.agents.tool_runtime.core_skills import core_skill_tools
from src.agents.turn_request import TurnRequest
from src.conversations.models import Conversation
from src.llm.chat import LLMEvent
from src.llm.events import SSEEventType
from src.messages.models import Message, MessageReference
from src.skills.models import ActorKind
from tests.llm_doubles import use_chat_everywhere
from tests.mock_data import agent_fields, conversation_fields


class InMemoryMessages:
    def __init__(self, *messages: Message):
        self.messages = list(messages)

    def save(self, message):
        self.messages.append(message)
        return message

    def find_by_conversation(self, conversation_id):
        return [m for m in self.messages if m.conversation_id == conversation_id]


class ConfiguredProvider:
    def find_by_provider(self, account_id, provider_name):
        return SimpleNamespace(account_id="account-1", encrypted_credentials="encrypted")


class Untouchable:
    """Stands in for a store mini has no business reading."""

    def __getattr__(self, name):
        pytest.fail(f"krishna-mini used {name}")


class ToolCallingProvider:
    """Makes up a tool call on its first call, though it was offered none, then answers."""

    def __init__(self):
        self.offered: list[list] = []

    async def stream_response(self, messages, credentials, tools=None, model=None, *, cache_key=None, reasoning_effort=None):
        self.offered.append(tools)
        if len(self.offered) == 1:
            yield LLMEvent(
                type="tool_use", content="", tool_name="core_memory_read", tool_input={"block": "human"},
                tool_use_id="call-1",
            )
        else:
            yield LLMEvent(type="text", content="Hello")


async def run_mini_turn(monkeypatch, *references: MessageReference) -> tuple[ToolCallingProvider, list]:
    """One turn of a krishna-mini agent whose model makes up a memory tool call, with `references` on the message."""
    model = ToolCallingProvider()
    use_chat_everywhere(monkeypatch, model)

    async def no_credentials(**kwargs):
        return {}

    monkeypatch.setattr("src.agents.provider_session.load_provider_credentials", no_credentials)
    agent = Agent(
        agent_name="Mini",
        agent_architecture="krishna-mini",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(title="T", agent_id=agent.agent_id, **conversation_fields("owner@example.com"))
    said = Message(
        conversation_id=conversation.conversation_id,
        created_by="owner@example.com",
        role="user",
        content="Read this",
        references=list(references),
    )
    architecture = get_agent_architecture("krishna-mini", message_repository=InMemoryMessages(said))
    architecture.provider_settings_repo = ConfiguredProvider()
    for store in ("memory_repo", "skill_runtime", "mcp_connector_service", "agent_kb_repo", "kb_repo"):
        setattr(architecture, store, Untouchable())

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="hi",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
            ),
        )
    ]

    assert not [event for event in events if event.event_type == SSEEventType.ERROR]
    [result] = [event for event in events if event.event_type == SSEEventType.TOOL_CALL_RESULT]
    assert result.success is False and "isn't available" in result.content
    return model, events


async def test_krishna_mini_loads_nothing_offers_no_tool_and_runs_none(monkeypatch):
    model, _ = await run_mini_turn(monkeypatch)

    assert model.offered == [[], []]


async def test_krishna_mini_is_offered_only_the_document_tools_once_a_file_is_attached(monkeypatch, dynamodb_table):
    model, _ = await run_mini_turn(monkeypatch, MessageReference(kind="document", id="doc-1", label="payslip.pdf"))

    offered = {tool["name"] for tool in model.offered[0]}
    assert offered == {tool.spec.definition["name"] for tool in core_skill_tools()}
