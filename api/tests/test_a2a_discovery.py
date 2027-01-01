from fastapi.testclient import TestClient

from tests.mock_data import AGENT_CREATE_REQUEST, agent_fields
from tools.a2a_agent_card_validator import validate_agent_card_payload


def _create_agent(test_client: TestClient, auth_headers: dict, *, name: str = "A2A Agent") -> str:
    payload = {
        **AGENT_CREATE_REQUEST,
        "agent_name": name,
        "agent_description": "  Helps with   A2A discovery.  ",
        "agent_persona": "SECRET PERSONA SHOULD NOT BE PUBLIC",
    }
    response = test_client.post("/agents", json=payload, headers=auth_headers)
    assert response.status_code == 201
    return str(response.json()["agent_id"])


def _create_api_key(test_client: TestClient, auth_headers: dict, agent_id: str) -> None:
    response = test_client.post(
        f"/agents/{agent_id}/api-keys",
        json={"name": "A2A Key", "allowed_origins": []},
        headers=auth_headers,
    )
    assert response.status_code == 201


def _enable_a2a(test_client: TestClient, auth_headers: dict, agent_id: str) -> None:
    response = test_client.put(
        f"/agents/{agent_id}/a2a-sharing",
        json={"enabled": True},
        headers=auth_headers,
    )
    assert response.status_code == 200


def test_common_well_known_agent_card_is_not_exposed(test_client: TestClient):
    """Test the common well-known Agent Card is not used for multi-agent discovery."""
    response = test_client.get("/.well-known/agent-card.json")

    assert response.status_code == 404


def test_registry_lists_only_enabled_agents(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test the registry lists only A2A-enabled agents."""
    from src.agents.models import Agent
    from src.agents.repository import AgentRepository
    from tests.mock_data import TEST_USER_EMAIL

    enabled_agent_id = _create_agent(test_client, auth_headers, name="Enabled Agent")
    disabled_agent = Agent(
        agent_name="Disabled Agent",
        agent_architecture=AGENT_CREATE_REQUEST["agent_architecture"],
        agent_provider=AGENT_CREATE_REQUEST["agent_provider"],
        agent_persona="SECRET PERSONA SHOULD NOT BE PUBLIC",
        agent_description="Disabled description",
        **agent_fields(TEST_USER_EMAIL),
        is_agent2agent_enabled=False,
    )
    AgentRepository().save(disabled_agent)
    _create_api_key(test_client, auth_headers, enabled_agent_id)
    _enable_a2a(test_client, auth_headers, enabled_agent_id)

    response = test_client.get("/a2a/agents")

    assert response.status_code == 200
    agents = response.json()["items"]
    agent_ids = {agent["id"] for agent in agents}
    assert enabled_agent_id in agent_ids
    assert disabled_agent.agent_id not in agent_ids


def test_list_a2a_agents_is_public_and_sanitized(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test public A2A agent summaries are built from safe Agent fields."""
    agent_id = _create_agent(test_client, auth_headers, name="  Public   Agent  ")
    _create_api_key(test_client, auth_headers, agent_id)
    _enable_a2a(test_client, auth_headers, agent_id)

    response = test_client.get("/a2a/agents")

    assert response.status_code == 200
    data = response.json()
    assert "nextCursor" not in data
    item = next(agent for agent in data["items"] if agent["id"] == agent_id)
    assert item["name"] == "Public Agent"
    assert item["description"] == "Helps with A2A discovery."
    assert item["agentCardUrl"].endswith(f"/a2a/agents/{agent_id}/card")
    assert "serviceUrl" not in item
    assert item["agentCard"]["name"] == "Public Agent"
    assert item["agentCard"]["supportedInterfaces"][0]["url"].endswith(f"/a2a/agents/{agent_id}")
    assert item["agentCard"]["supportedInterfaces"][0]["protocolBinding"] == "JSONRPC"
    assert {interface["protocolBinding"] for interface in item["agentCard"]["supportedInterfaces"]} == {"JSONRPC"}
    assert "documentationUrl" not in item["agentCard"]
    assert "tenant" not in item["agentCard"].get("provider", {})
    assert "apiKeySecurityScheme" not in item["agentCard"]["securitySchemes"]["agentApiKey"]
    oauth_scheme = item["agentCard"]["securitySchemes"]["oauth2ClientCredentials"]["oauth2SecurityScheme"]
    assert oauth_scheme["flows"]["clientCredentials"]["tokenUrl"].endswith("/a2a/oauth/token")
    assert "a2a:message" in oauth_scheme["flows"]["clientCredentials"]["scopes"]
    assert item["agentCard"]["securityRequirements"][0]["schemes"]["oauth2ClientCredentials"]["list"] == [
        "a2a:message",
        "a2a:tasks",
    ]
    validate_agent_card_payload(item["agentCard"])
    assert "SECRET PERSONA" not in response.text


def test_agent_scoped_card_requires_enabled_agent(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test disabled agents do not expose an agent-scoped card."""
    agent_id = _create_agent(test_client, auth_headers)

    response = test_client.get(f"/a2a/agents/{agent_id}/card")

    assert response.status_code == 404


def test_agent_scoped_card_is_public_for_enabled_agent(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test enabled agents expose a sanitized agent-scoped card."""
    agent_id = _create_agent(test_client, auth_headers, name="Public A2A Agent")
    _create_api_key(test_client, auth_headers, agent_id)
    _enable_a2a(test_client, auth_headers, agent_id)

    response = test_client.get(f"/a2a/agents/{agent_id}/card")

    assert response.status_code == 200
    data = response.json()
    assert data["name"] == "Public A2A Agent"
    assert data["description"] == "Helps with A2A discovery."
    assert data["supportedInterfaces"][0]["url"].endswith(f"/a2a/agents/{agent_id}")
    assert data["supportedInterfaces"][0]["protocolBinding"] == "JSONRPC"
    assert {interface["protocolBinding"] for interface in data["supportedInterfaces"]} == {"JSONRPC"}
    assert data["capabilities"]["streaming"] is False
    assert data["skills"][0]["id"] == "chat"
    assert "SECRET PERSONA" not in response.text
    validate_agent_card_payload(data)


def test_agent_scoped_well_known_card_is_not_exposed(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test enabled agents do not expose well-known agent card URLs."""
    agent_id = _create_agent(test_client, auth_headers, name="Public A2A Agent")
    _create_api_key(test_client, auth_headers, agent_id)
    _enable_a2a(test_client, auth_headers, agent_id)

    response = test_client.get(f"/.well-known/agents/{agent_id}/agent-card.json")

    assert response.status_code == 404


def test_agent_scoped_card_does_not_expose_installed_internal_skills(
    test_client: TestClient,
    auth_headers: dict,
):
    """Test public agent cards do not publish installed skill metadata."""
    from src.skills.models import AgentSkill
    from src.skills.repository import AgentSkillRepository
    from tests.mock_data import TEST_USER_EMAIL

    agent_id = _create_agent(test_client, auth_headers, name="Skilled A2A Agent")
    _create_api_key(test_client, auth_headers, agent_id)
    _enable_a2a(test_client, auth_headers, agent_id)

    repository = AgentSkillRepository()
    repository.save(
        AgentSkill(
            agent_id=agent_id,
            installed_skill_id="send-email-primary",
            skill_id="send_email",
            namespace="email",
            skill_name="Send Email",
            skill_description="Send a templated email to configured recipients.",
            enabled=True,
            config={"to": "private@example.com"},
            installed_by=TEST_USER_EMAIL,
        )
    )
    repository.save(
        AgentSkill(
            agent_id=agent_id,
            installed_skill_id="disabled-skill",
            skill_id="disabled_skill",
            namespace="internal",
            skill_name="Disabled Skill",
            skill_description="This should not be published.",
            enabled=False,
            installed_by=TEST_USER_EMAIL,
        )
    )

    response = test_client.get(f"/a2a/agents/{agent_id}/card")

    assert response.status_code == 200
    data = response.json()
    skills_by_id = {skill["id"]: skill for skill in data["skills"]}
    assert "chat" in skills_by_id
    assert "send-email-primary" not in skills_by_id
    assert "disabled-skill" not in skills_by_id
    assert "Send Email" not in response.text
    assert "private@example.com" not in response.text
    assert "This should not be published" not in response.text


def test_blocking_a2a_handlers_run_off_the_event_loop():
    """Sync DynamoDB scans inside `async def` handlers froze the whole API in production."""
    import inspect

    from src.a2a.router import get_a2a_task, get_agent_card, list_a2a_agents, list_a2a_tasks

    for handler in (list_a2a_agents, get_agent_card, list_a2a_tasks, get_a2a_task):
        assert not inspect.iscoroutinefunction(handler), handler.__name__


def test_the_registry_pages_follows_changes_and_never_scans(dynamodb_table):
    from src.agents.models import Agent
    from src.agents.repository import AgentRepository
    from tests.mock_data import TEST_USER_EMAIL

    repository = AgentRepository()
    first, second, third = [
        repository.save(
            Agent(
                agent_name=name,
                agent_architecture=AGENT_CREATE_REQUEST["agent_architecture"],
                agent_provider=AGENT_CREATE_REQUEST["agent_provider"],
                agent_persona="persona",
                **agent_fields(TEST_USER_EMAIL),
                is_agent2agent_enabled=True,
            )
        )
        for name in ("First", "Second", "Third")
    ]

    page = repository.list_agent2agent_enabled(limit=2)
    assert [agent.agent_name for agent in page.items] == ["First", "Second"]
    rest = repository.list_agent2agent_enabled(limit=2, cursor=page.cursor)
    assert [agent.agent_name for agent in rest.items] == ["Third"]

    first.is_agent2agent_enabled = False
    repository.save(first)
    repository.delete(second.account_id, second.agent_id)
    # Removed by some other path, which leaves its marker behind
    dynamodb_table.delete_item(Key={"pk": third.pk, "sk": third.sk})

    assert repository.list_agent2agent_enabled().items == []
    assert "Item" not in dynamodb_table.get_item(Key={"pk": f"Work#A2AAgent#{third.agent_id}", "sk": "Work"})
