"""Confirms the per-agent Ollama thinking-mode choice actually reaches the
provider call in both agent architectures, not just the pure merge function."""

from src.agents.architectures.krishna_memgpt import KrishnaMemGPTArchitecture
from src.agents.architectures.krishna_mini import KrishnaMiniArchitecture
from src.agents.models import Agent
from src.agents.turn_request import TurnRequest
from src.conversations.models import Conversation
from src.memory.snapshot import CoreMemorySnapshot
from src.skills.models import ActorKind
from tests.mock_data import agent_fields, conversation_fields
from tests.llm_doubles import use_chat_everywhere


class FakeMessageRepository:
    def __init__(self):
        self.messages = []

    def save(self, message):
        self.messages.append(message)
        return message

    def find_by_conversation(self, conversation_id):
        return [m for m in self.messages if m.conversation_id == conversation_id]


class FakeProviderSettingsRepository:
    def find_by_provider(self, user_email, provider_name):
        class FakeProviderSettings:
            account_id = "account-1"
            encrypted_credentials = "encrypted"

        return FakeProviderSettings()


EMPTY_MEMORY = CoreMemorySnapshot(block_defs=[], blocks={})


class FakeSkillRuntime:
    def list_usable(self, agent_id, actor_kind):
        return []


class FakeMCPConnectorService:
    def list_agent_connections(self, **kwargs):
        return []


class RecordingProvider:
    """Captures the credentials dict it was actually called with."""

    def __init__(self):
        self.received_credentials = None

    async def stream_response(self, messages, credentials, tools=None, model=None, *, cache_key=None):
        self.received_credentials = credentials
        if False:
            yield None
        return


async def fake_load_provider_credentials(**kwargs):
    return {"endpoint_url": "http://ollama.test:11434"}


def _ollama_agent(thinking_mode) -> Agent:
    return Agent(
        agent_name="Ollama Agent",
        agent_architecture="krishna-memgpt",
        agent_provider="Ollama",
        agent_model="qwen3:8b",
        agent_persona="Helpful",
        agent_ollama_thinking=thinking_mode,
        **agent_fields("owner@example.com"),
    )


async def test_krishna_memgpt_forwards_the_agents_thinking_choice_to_the_provider(monkeypatch):
    recording_provider = RecordingProvider()
    use_chat_everywhere(monkeypatch, recording_provider)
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
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = _ollama_agent("enabled")
    conversation = Conversation(title="T", agent_id=agent.agent_id, **conversation_fields("owner@example.com"))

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
                attachments=[],
            ),
        )
    ]

    assert not [e for e in events if e.event_type.name == "ERROR"]
    assert recording_provider.received_credentials == {
        "endpoint_url": "http://ollama.test:11434",
        "think": True,
    }


async def test_krishna_memgpt_sends_no_think_key_when_the_agent_has_no_preference(monkeypatch):
    recording_provider = RecordingProvider()
    use_chat_everywhere(monkeypatch, recording_provider)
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
    architecture._build_system_prompt = lambda *args, **kwargs: "system prompt"

    agent = _ollama_agent(None)
    conversation = Conversation(title="T", agent_id=agent.agent_id, **conversation_fields("owner@example.com"))

    async for _ in architecture.handle_message(
        TurnRequest(
            agent=agent,
            conversation=conversation,
            user_message="hi",
            owner_email="owner@example.com",
            actor_email="owner@example.com",
            actor_id="owner@example.com",
            actor_kind=ActorKind.OWNER,
            attachments=[],
        ),
    ):
        pass

    assert "think" not in recording_provider.received_credentials


async def test_krishna_mini_forwards_the_agents_thinking_choice_to_the_provider(monkeypatch):
    recording_provider = RecordingProvider()
    use_chat_everywhere(monkeypatch, recording_provider)
    monkeypatch.setattr(
        "src.agents.provider_session.load_provider_credentials",
        fake_load_provider_credentials,
    )

    architecture = KrishnaMiniArchitecture()
    architecture.message_repo = FakeMessageRepository()
    architecture.provider_settings_repo = FakeProviderSettingsRepository()

    agent = _ollama_agent("disabled")
    agent.agent_architecture = "krishna-mini"
    conversation = Conversation(title="T", agent_id=agent.agent_id, **conversation_fields("owner@example.com"))

    async for _ in architecture.handle_message(
        TurnRequest(
            agent=agent,
            conversation=conversation,
            user_message="hi",
            owner_email="owner@example.com",
            actor_email="owner@example.com",
            actor_id="owner@example.com",
            actor_kind=ActorKind.OWNER,
        ),
    ):
        pass

    assert recording_provider.received_credentials == {
        "endpoint_url": "http://ollama.test:11434",
        "think": False,
    }
