"""The per-agent reasoning effort: what each model offers in the agent forms, how the choice is stored and checked,
and that it reaches the provider call."""

from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from src.agents.architectures.krishna import KrishnaArchitecture
from src.agents.krishna_profiles import KRISHNA_MEMGPT, KRISHNA_MINI
from src.agents.models import Agent
from src.agents.schemas import get_create_agent_form, get_update_agent_form
from src.agents.turn_request import TurnRequest
from src.conversations.models import AutomationConversation, Conversation, ReasoningChoice
from src.llm.models import ModelInfo, chat_capabilities
from src.memory.snapshot import CoreMemorySnapshot
from src.skills.models import ActorKind
from tests.llm_doubles import ListedModels, use_chat_everywhere, use_provider
from tests.mock_data import AGENT_CREATE_REQUEST, TEST_USER_EMAIL, agent_fields, conversation_fields


def _agent(**fields) -> Agent:
    return Agent(
        **{
            "agent_name": "A",
            "agent_architecture": "krishna-mini",
            "agent_provider": "Anthropic",
            "agent_model": "thinker",
            "agent_persona": "p",
            **agent_fields(TEST_USER_EMAIL),
            **fields,
        }
    )


@pytest.mark.parametrize("unchosen", [None, "", "default"])
def test_the_model_default_is_stored_as_no_choice(unchosen):
    agent = _agent(agent_reasoning_effort=unchosen)

    assert agent.agent_reasoning_effort is None
    assert agent.to_response().agent_reasoning_effort == "default"


def test_a_choice_survives_storage():
    restored = Agent.from_dynamo_item(_agent(agent_reasoning_effort="high").to_dynamo_item())

    assert restored.agent_reasoning_effort == "high"


@pytest.mark.parametrize(("stored", "effort"), [("enabled", "on"), ("disabled", "none"), (None, None)])
def test_an_agent_saved_with_the_old_ollama_setting_keeps_its_choice(stored, effort):
    item = _agent().to_dynamo_item()
    del item["agent_reasoning_effort"]
    item["agent_ollama_thinking"] = stored

    assert Agent.from_dynamo_item(item).agent_reasoning_effort == effort


@pytest.mark.parametrize(
    ("changes", "effort"),
    [
        ({"agent_persona": "new"}, "high"),
        ({"agent_model": "thinker"}, "high"),
        ({"agent_model": "other"}, None),
        ({"agent_provider": "Bedrock"}, None),
        ({"agent_model": "other", "agent_reasoning_effort": "low"}, "low"),
    ],
)
def test_the_effort_is_chosen_for_one_model(changes, effort):
    assert _agent(agent_reasoning_effort="high").updated(changes).agent_reasoning_effort == effort


def test_both_agent_forms_offer_the_effort_by_provider_and_model():
    for form in (get_create_agent_form(), get_update_agent_form("agent-1")):
        field = next(f for f in form.form_inputs if f.name == "agent_reasoning_effort")

        assert field.is_optional
        assert (field.options_filter.within, field.options_filter.field) == (["agent_provider"], "agent_model")


def _model(name: str, efforts: list[str]) -> ModelInfo:
    return ModelInfo(
        model_id=name, model_name=name, display_name=name, provider="anthropic",
        capabilities=chat_capabilities(reads_images=False), reasoning_efforts=efforts,
    )


@pytest.fixture
def listed(monkeypatch, test_client: TestClient, auth_headers: dict):
    """An account with Anthropic set up, listing one model that offers efforts and one that doesn't."""
    test_client.post("/settings/providers/Anthropic", json={"api_key": "sk-test"}, headers=auth_headers)
    use_provider(
        monkeypatch, "Anthropic", catalog=ListedModels([_model("thinker", ["low", "xhigh"]), _model("plain", [])])
    )


def _create(test_client, auth_headers, **fields):
    body = {**AGENT_CREATE_REQUEST, "agent_provider": "Anthropic", "agent_model": "thinker", **fields}
    return test_client.post("/agents", json=body, headers=auth_headers)


def test_the_form_lists_each_models_efforts_under_its_provider(listed, test_client, auth_headers):
    form = test_client.get("/agents/supported-models", headers=auth_headers).json()
    field = next(f for f in form["form_inputs"] if f["name"] == "agent_reasoning_effort")

    offered = {(option.get("group"), option["value"], option["label"]) for option in field["options"]}
    assert offered >= {
        (None, "default", "Model default"),
        ("Anthropic/thinker", "low", "Low"),
        ("Anthropic/thinker", "xhigh", "Extra high"),
    }
    assert not any(group == "Anthropic/plain" for group, _, _ in offered)


def test_an_agent_is_created_only_with_an_effort_its_model_offers(listed, test_client, auth_headers):
    refused = _create(test_client, auth_headers, agent_model="plain", agent_reasoning_effort="low")
    assert refused.status_code == 400 and "reasoning effort 'low'" in refused.json()["detail"]

    created = _create(test_client, auth_headers, agent_reasoning_effort="low")
    assert created.status_code == 201 and created.json()["agent_reasoning_effort"] == "low"


def test_an_update_checks_the_new_choice_and_a_model_change_drops_the_old_one(listed, test_client, auth_headers):
    agent_id = _create(test_client, auth_headers).json()["agent_id"]

    def update(**changes):
        return test_client.put(f"/agents/{agent_id}", json=changes, headers=auth_headers)

    assert update(agent_reasoning_effort="max").status_code == 400
    assert update(agent_reasoning_effort="xhigh").json()["agent_reasoning_effort"] == "xhigh"
    assert update(agent_description="d").json()["agent_reasoning_effort"] == "xhigh"
    assert update(agent_model="plain").json()["agent_reasoning_effort"] == "default"
    assert update(agent_model="thinker", agent_reasoning_effort="low").json()["agent_reasoning_effort"] == "low"
    assert update(agent_reasoning_effort="default").json()["agent_reasoning_effort"] == "default"


def test_an_update_with_a_value_of_the_wrong_type_is_refused(test_client, auth_headers):
    agent_id = test_client.post("/agents", json=AGENT_CREATE_REQUEST, headers=auth_headers).json()["agent_id"]

    response = test_client.put(f"/agents/{agent_id}", json={"session_timeout_minutes": "soon"}, headers=auth_headers)

    assert response.status_code == 400 and response.json()["detail"] == "Invalid value for session_timeout_minutes"


class RecordingChat:
    def __init__(self):
        self.efforts: list[str | None] = []

    async def stream_response(self, messages, credentials, tools=None, model=None, *, cache_key=None, reasoning_effort=None):
        self.efforts.append(reasoning_effort)
        if False:
            yield None


async def _efforts_of_a_turn(monkeypatch, profile, actor_kind=ActorKind.OWNER, choice=None) -> set:
    """The efforts the provider is called with during one turn of an agent set to "high"."""
    chat = RecordingChat()
    use_chat_everywhere(monkeypatch, chat)

    async def credentials(**kwargs):
        return {"api_key": "k"}

    monkeypatch.setattr("src.agents.provider_session.load_provider_credentials", credentials)

    saved: list = []
    architecture = KrishnaArchitecture(profile)
    architecture.message_repo = SimpleNamespace(save=lambda m: saved.append(m) or m, find_by_conversation=lambda _: saved)
    architecture.provider_settings_repo = SimpleNamespace(
        find_by_provider=lambda *_: SimpleNamespace(account_id="account-1", encrypted_credentials="x")
    )
    architecture.skill_runtime = SimpleNamespace(list_usable=lambda *_: [])
    architecture.mcp_connector_service = SimpleNamespace(list_agent_connections=lambda **_: [])
    architecture._get_linked_kb_ids = lambda agent: []
    architecture._load_core_memory_snapshot = lambda *_: CoreMemorySnapshot(block_defs=[], blocks={})
    agent = _agent(agent_reasoning_effort="high")

    async for _ in architecture.handle_message(
        TurnRequest(
            agent=agent,
            conversation=Conversation(
                title="T", agent_id=agent.agent_id, reasoning_choice=choice, **conversation_fields(TEST_USER_EMAIL)
            ),
            user_message="hi",
            owner_email=TEST_USER_EMAIL,
            actor_email=TEST_USER_EMAIL,
            actor_id=TEST_USER_EMAIL,
            actor_kind=actor_kind,
        ),
    ):
        pass

    return set(chat.efforts)


@pytest.mark.parametrize("profile", [KRISHNA_MINI, KRISHNA_MEMGPT], ids=["mini", "memgpt"])
async def test_a_turn_calls_the_provider_with_the_agents_effort(monkeypatch, profile):
    assert await _efforts_of_a_turn(monkeypatch, profile) == {"high"}


def _chat(test_client, auth_headers, agent_id):
    body = {"title": "T", "agent_id": agent_id}
    return test_client.post("/conversations/", json=body, headers=auth_headers).json()["conversation_id"]


def _offered(test_client, auth_headers, agent_id, conversation_id=None):
    params = {"conversation_id": conversation_id} if conversation_id else {}
    form = test_client.get(f"/agents/{agent_id}/chat-settings", params=params, headers=auth_headers).json()
    return form["form_inputs"]


def _choose(test_client, auth_headers, agent_id, conversation_id, effort):
    return test_client.put(
        f"/agents/{agent_id}/{conversation_id}/chat-settings", json={"reasoning_effort": effort}, headers=auth_headers
    )


def test_a_chat_offers_its_models_efforts_and_remembers_the_one_chosen(listed, test_client, auth_headers):
    agent_id = _create(test_client, auth_headers, agent_reasoning_effort="low").json()["agent_id"]
    conversation_id = _chat(test_client, auth_headers, agent_id)

    [new_chat] = _offered(test_client, auth_headers, agent_id)
    assert new_chat["value"] == "default"
    assert [option["label"] for option in new_chat["options"]] == ["Default effort (Low)", "Low effort", "Extra high effort"]

    assert _choose(test_client, auth_headers, agent_id, conversation_id, "max").status_code == 400
    assert _choose(test_client, auth_headers, agent_id, conversation_id, "xhigh").status_code == 204
    assert _offered(test_client, auth_headers, agent_id, conversation_id)[0]["value"] == "xhigh"

    assert _choose(test_client, auth_headers, agent_id, conversation_id, "default").status_code == 204
    assert _offered(test_client, auth_headers, agent_id, conversation_id)[0]["value"] == "default"


def test_a_chats_choice_is_dropped_when_the_agent_changes_model(listed, test_client, auth_headers):
    agent_id = _create(test_client, auth_headers).json()["agent_id"]
    conversation_id = _chat(test_client, auth_headers, agent_id)
    _choose(test_client, auth_headers, agent_id, conversation_id, "low")

    test_client.put(f"/agents/{agent_id}", json={"agent_model": "plain"}, headers=auth_headers)

    assert _offered(test_client, auth_headers, agent_id, conversation_id) == []


@pytest.mark.parametrize(
    ("actor_kind", "chosen_for", "sent"),
    [
        (ActorKind.OWNER, "thinker", "max"),
        (ActorKind.OWNER, "another-model", "high"),
        (ActorKind.MEMBER, "thinker", "high"),
    ],
)
async def test_a_turn_takes_the_chats_effort_only_for_the_owner_and_the_same_model(monkeypatch, actor_kind, chosen_for, sent):
    choice = ReasoningChoice(effort="max", provider="Anthropic", model=chosen_for)

    assert await _efforts_of_a_turn(monkeypatch, KRISHNA_MINI, actor_kind, choice) == {sent}


@pytest.mark.parametrize(
    ("kind", "fields"),
    [(Conversation, {}), (AutomationConversation, {"automation_id": "a", "automation_run_id": "r"})],
)
def test_a_stored_conversation_keeps_its_choice(kind, fields):
    choice = ReasoningChoice(effort="low", provider="Anthropic", model="thinker")
    conversation = kind(title="T", agent_id="a", reasoning_choice=choice, **fields, **conversation_fields(TEST_USER_EMAIL))

    assert kind.from_dynamo_item(conversation.to_dynamo_item()).reasoning_choice == choice
