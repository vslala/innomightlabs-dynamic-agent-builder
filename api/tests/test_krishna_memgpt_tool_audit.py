import json

from src.agents.agentic_loop import PromptRefreshNeeded, TurnComplete
from src.agents.architectures.krishna_memgpt import KrishnaMemGPTArchitecture
from src.agents.architectures.krishna_memgpt_families import TOOL_FAMILIES
from src.agents.tool_runtime.families import active_families
from src.agents.tool_display import derive_display_tool
from src.agents.models import Agent
from src.agents.runtime_state import AgentTurnState
from src.agents.tool_audit import ToolCallAuditMessage
from src.agents.turn_request import TurnRequest
from src.conversations.models import Conversation
from src.memory.snapshot import CoreMemorySnapshot
from src.llm.events import SSEEvent, SSEEventType
from src.skills.models import ActorKind
from tests.mock_data import account_for, agent_fields, conversation_fields
from tests.llm_doubles import use_chat_everywhere


class FakeMessageRepository:
    def __init__(self):
        self.messages = []

    def save(self, message):
        self.messages.append(message)
        return message

    def find_by_conversation(self, conversation_id):
        return [
            message
            for message in self.messages
            if message.conversation_id == conversation_id
        ]


class FakeProviderSettingsRepository:
    def find_by_provider(self, owner_email, provider_name):
        class FakeProviderSettings:
            encrypted_credentials = "encrypted"

        return FakeProviderSettings()


class FakeSkillRuntime:
    def list_usable(self, agent_id, actor_kind):
        return []


#: An agent with memory blocks defined but nothing stored in them.
EMPTY_MEMORY = CoreMemorySnapshot(block_defs=[], blocks={})


JIRA = type("Connection", (), {"mcp_id": "mcp-1", "name": "Jira"})()


class FakeMCPConnectorService:
    def list_agent_connections(self, **kwargs):
        return [JIRA]


def _tool_call(tool_call_id: str, tool_name: str, tool_args: dict):
    """The pair of events the loop streams for one tool call.

    Mirrors the real loop, display-name unwrapping included, so these tests
    exercise what the architecture actually receives.
    """
    display_name, display_args = derive_display_tool(tool_name, tool_args)
    return [
        SSEEvent(
            event_type=SSEEventType.TOOL_CALL_START,
            content=f"Calling {tool_name}...",
            tool_call_id=tool_call_id,
            tool_name=tool_name,
            tool_args=tool_args,
            display_tool_name=display_name,
            display_tool_args=display_args,
        ),
        SSEEvent(
            event_type=SSEEventType.TOOL_CALL_RESULT,
            content="",
            tool_call_id=tool_call_id,
            tool_name=tool_name,
            success=True,
            display_tool_name=display_name,
            display_tool_args=display_args,
        ),
    ]


def _fake_loop(*items):
    async def loop(**kwargs):
        for item in items:
            yield item

    return loop


def _with_result(events: list, result: str) -> list:
    events[-1] = events[-1].model_copy(update={"content": result})
    return events


fake_run_agentic_tool_loop = _fake_loop(
    *_with_result(
        _tool_call("tooluse_1", "search_docs", {"query": "pricing"}), "pricing result"
    ),
    SSEEvent(event_type=SSEEventType.AGENT_RESPONSE_TO_USER, content="final answer"),
    TurnComplete(full_text="final answer"),
)

fake_mcp_tool_call_loop = _fake_loop(
    *_with_result(
        _tool_call(
            "tooluse_mcp",
            "call_mcp_tool",
            {
                "mcp_id": "atlassian",
                "tool_name": "searchJiraIssuesUsingJql",
                "arguments": {"jql": "project = KAN"},
            },
        ),
        "[]",
    ),
    SSEEvent(event_type=SSEEventType.AGENT_RESPONSE_TO_USER, content="no issues found"),
    TurnComplete(full_text="no issues found"),
)

fake_prompt_refresh_loop = _fake_loop(PromptRefreshNeeded(), TurnComplete(full_text=""))

fake_empty_tool_turn_loop = _fake_loop(
    *_with_result(
        _tool_call("tooluse_empty", "search_docs", {"query": "pricing"}), "pricing result"
    ),
    TurnComplete(full_text=""),
)

fake_canvas_tool_loop = _fake_loop(
    *_with_result(
        _tool_call("tooluse_canvas", "render_canvas", {"title": "Revenue"}),
        json.dumps(
            {
                "ok": True,
                "type": "canvas_artifact",
                "artifact_id": "artifact-1",
                "title": "Revenue",
                "caption": "Q1 revenue",
                "mime_type": "text/html",
            }
        ),
    ),
    SSEEvent(event_type=SSEEventType.AGENT_RESPONSE_TO_USER, content="Here is your chart"),
    TurnComplete(full_text="Here is your chart"),
)


async def fake_load_provider_credentials(**kwargs):
    return {}


async def test_krishna_memgpt_saves_tool_call_as_system_message(monkeypatch):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_run_agentic_tool_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMemGPTArchitecture()
    message_repo = FakeMessageRepository()
    architecture.message_repo = message_repo
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = Agent(
        agent_name="Audit Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(
        title="Audit",
        agent_id=agent.agent_id,
        **conversation_fields("owner@example.com"),
    )

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="Run a search",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
                attachments=[],
            ),
        )
    ]

    assert not [event for event in events if event.event_type == SSEEventType.ERROR]
    assert [event.event_type for event in events] == [
        SSEEventType.USER_MESSAGE_SAVED,
        SSEEventType.LIFECYCLE_NOTIFICATION,
        SSEEventType.LIFECYCLE_NOTIFICATION,
        SSEEventType.LIFECYCLE_NOTIFICATION,
        SSEEventType.LIFECYCLE_NOTIFICATION,
        SSEEventType.TOOL_CALL_START,
        SSEEventType.TOOL_CALL_RESULT,
        SSEEventType.AGENT_RESPONSE_TO_USER,
        SSEEventType.ASSISTANT_MESSAGE_SAVED,
        SSEEventType.STREAM_COMPLETE,
    ]
    assert events[0].message_id == message_repo.messages[0].message_id
    assert events[-2].message_id == message_repo.messages[-1].message_id
    assert events[-1].message_id is None
    assert [message.role for message in message_repo.messages] == [
        "user",
        "system",
        "assistant",
    ]

    audit_payload = json.loads(message_repo.messages[1].content)
    audit = ToolCallAuditMessage(**audit_payload)
    assert audit.tool_call_id == "tooluse_1"
    assert audit.sequence == 1
    assert audit.tool_name == "search_docs"
    assert audit.tool_args == {"query": "pricing"}
    assert audit.result == "pricing result"
    assert audit.success is True


async def test_krishna_memgpt_unwraps_call_mcp_tool_for_display(monkeypatch):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_mcp_tool_call_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMemGPTArchitecture()
    architecture.message_repo = FakeMessageRepository()
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = Agent(
        agent_name="Audit Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(
        title="Audit",
        agent_id=agent.agent_id,
        **conversation_fields("owner@example.com"),
    )

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="Search Jira",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
                attachments=[],
            ),
        )
    ]

    start_event = next(event for event in events if event.event_type == SSEEventType.TOOL_CALL_START)
    result_event = next(event for event in events if event.event_type == SSEEventType.TOOL_CALL_RESULT)

    # Raw wrapper values are preserved for audit/debug views.
    assert start_event.tool_name == "call_mcp_tool"
    assert start_event.tool_args == {
        "mcp_id": "atlassian",
        "tool_name": "searchJiraIssuesUsingJql",
        "arguments": {"jql": "project = KAN"},
    }
    # Display fields carry the unwrapped, real MCP tool identity.
    assert start_event.display_tool_name == "searchJiraIssuesUsingJql"
    assert start_event.display_tool_args == {"jql": "project = KAN"}

    assert result_event.tool_name == "call_mcp_tool"
    assert result_event.display_tool_name == "searchJiraIssuesUsingJql"
    assert result_event.display_tool_args == {"jql": "project = KAN"}


async def test_prompt_refresh_preserves_enabled_mcp_connections(monkeypatch):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_prompt_refresh_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMemGPTArchitecture()
    architecture.message_repo = FakeMessageRepository()
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture.mcp_connector_service = FakeMCPConnectorService()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY

    prompt_calls = []

    def fake_build_system_prompt(**kwargs):
        prompt_calls.append(kwargs)
        return "system prompt"

    monkeypatch.setattr("src.agents.architectures.krishna_memgpt.build_krishna_memgpt_system_prompt", fake_build_system_prompt)

    agent = Agent(
        agent_name="Audit Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(
        title="Audit",
        agent_id=agent.agent_id,
        **conversation_fields("owner@example.com"),
    )

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="Remember and then use Jira",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
                attachments=[],
            ),
        )
    ]

    assert not [event for event in events if event.event_type == SSEEventType.ERROR]
    assert len(prompt_calls) == 2
    for call in prompt_calls:
        assert any("<mcp_connectors>" in section and "Jira" in section for section in call["tool_sections"])


async def test_every_prompt_of_the_turn_gets_the_instructions_with_macros_expanded(monkeypatch, dynamodb_table):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_prompt_refresh_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMemGPTArchitecture()
    architecture.message_repo = FakeMessageRepository()
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture.mcp_connector_service = FakeMCPConnectorService()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY

    instructions_seen = []

    def fake_build_system_prompt(**kwargs):
        instructions_seen.append(kwargs["agent_persona"])
        return "system prompt"

    monkeypatch.setattr("src.agents.architectures.krishna_memgpt.build_krishna_memgpt_system_prompt", fake_build_system_prompt)

    agent = Agent(
        agent_name="Audit Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful. {{ lead_form:demo-request }}",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(title="Audit", agent_id=agent.agent_id, **conversation_fields("owner@example.com"))

    async for _ in architecture.handle_message(
        TurnRequest(
            agent=agent,
            conversation=conversation,
            user_message="Remember and then use Jira",
            owner_email="owner@example.com",
            actor_email="owner@example.com",
            actor_id="owner@example.com",
            actor_kind=ActorKind.OWNER,
            attachments=[],
        ),
    ):
        pass

    assert instructions_seen == ['Helpful. [lead form "demo-request" not found]'] * 2


async def test_krishna_memgpt_empty_tool_turn_emits_and_persists_a_record_of_what_ran(monkeypatch):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_empty_tool_turn_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMemGPTArchitecture()
    message_repo = FakeMessageRepository()
    architecture.message_repo = message_repo
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = Agent(
        agent_name="Audit Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(
        title="Audit",
        agent_id=agent.agent_id,
        **conversation_fields("owner@example.com"),
    )

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="Run a search",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
                attachments=[],
            ),
        )
    ]

    response_events = [
        event
        for event in events
        if event.event_type == SSEEventType.AGENT_RESPONSE_TO_USER
    ]

    assert not [event for event in events if event.event_type == SSEEventType.ERROR]
    assert len(response_events) == 1
    assert response_events[0].content
    assert "I ran 1 tool call (search_docs)" in response_events[0].content
    assert events[-2].event_type == SSEEventType.ASSISTANT_MESSAGE_SAVED
    assert events[-1].event_type == SSEEventType.STREAM_COMPLETE
    assert [message.role for message in message_repo.messages] == [
        "user",
        "system",
        "assistant",
    ]
    assert message_repo.messages[-1].content == response_events[0].content


async def test_krishna_memgpt_attaches_canvas_artifact_to_assistant_message(monkeypatch):
    monkeypatch.setattr(
        "src.agents.architectures.krishna_memgpt.run_agentic_tool_loop",
        fake_canvas_tool_loop,
    )
    use_chat_everywhere(monkeypatch, object())
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )
    monkeypatch.setattr(
        "src.agents.tool_results.settings.api_base_url",
        "https://api.example.com",
    )

    architecture = KrishnaMemGPTArchitecture()
    message_repo = FakeMessageRepository()
    architecture.message_repo = message_repo
    architecture.provider_settings_repo = FakeProviderSettingsRepository()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda agent_id, user_id: EMPTY_MEMORY
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = Agent(
        agent_name="Canvas Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Bedrock",
        agent_persona="Helpful",
        **agent_fields("owner@example.com"),
    )
    conversation = Conversation(
        title="Canvas",
        agent_id=agent.agent_id,
        **conversation_fields("owner@example.com"),
    )

    events = [
        event
        async for event in architecture.handle_message(
            TurnRequest(
                agent=agent,
                conversation=conversation,
                user_message="Chart Q1 revenue",
                owner_email="owner@example.com",
                actor_email="owner@example.com",
                actor_id="owner@example.com",
                actor_kind=ActorKind.OWNER,
                attachments=[],
            ),
        )
    ]

    canvas_events = [event for event in events if event.event_type == SSEEventType.CANVAS_ARTIFACT_READY]
    assert len(canvas_events) == 1
    assert canvas_events[0].canvas_artifact_id == "artifact-1"
    assert canvas_events[0].canvas_title == "Revenue"
    assert canvas_events[0].canvas_caption == "Q1 revenue"
    assert canvas_events[0].canvas_content_url == "https://api.example.com/artifacts/artifact-1/content"

    assistant_messages = [message for message in message_repo.messages if message.role == "assistant"]
    assert len(assistant_messages) == 1
    assert len(assistant_messages[0].canvases) == 1
    assert assistant_messages[0].canvases[0].artifact_id == "artifact-1"
    assert assistant_messages[0].canvases[0].title == "Revenue"


def test_krishna_memgpt_builds_tool_definitions_from_command_registry():
    architecture = KrishnaMemGPTArchitecture()
    architecture.skill_runtime = FakeSkillRuntime()
    architecture.mcp_connector_service = FakeMCPConnectorService()

    state = AgentTurnState(
        owner_email="owner@example.com",
        account_id=account_for("owner@example.com"),
        actor_email="owner@example.com",
        actor_id="owner@example.com",
        actor_kind=ActorKind.OWNER,
        conversation_id="conversation-1",
        agent_id="agent-1",
        model_name="test-model",
        user_message="hello",
    )
    state.linked_kb_ids = ["kb-1"]
    state.enabled_skills = [object()]
    state.enabled_mcp_connections = [object()]

    tool_names = {
        definition["name"]
        for definition in architecture.tool_registry.definitions_for_categories(
            {family.category for family in active_families(TOOL_FAMILIES, state)}
        )
    }

    assert "core_memory_append" in tool_names
    assert "knowledge_base_search" in tool_names
    assert "load_skill" in tool_names
    assert "execute_skill_action" in tool_names
    assert "list_mcp_tools" in tool_names
    assert "call_mcp_tool" in tool_names
