"""
Pytest fixtures for tests.
"""

import os

# Set environment variables BEFORE any other imports
# This ensures settings module loads with test values
os.environ["DYNAMODB_TABLE"] = "test-table"
os.environ["AWS_REGION_NAME"] = "us-east-1"
# The account deletion Lambda reads this one, and moto's table is in us-east-1 whatever the developer's shell says
os.environ["AWS_REGION"] = "us-east-1"
os.environ["AWS_ACCESS_KEY_ID"] = "testing"
os.environ["AWS_SECRET_ACCESS_KEY"] = "testing"
os.environ["JWT_SECRET"] = "test-secret"
os.environ["OPENAI_OAUTH_CLIENT_ID"] = "test-openai-client-id"
os.environ["GOOGLE_CLIENT_ID"] = "test-google-client-id"
os.environ["GOOGLE_CLIENT_SECRET"] = "test-google-client-secret"
os.environ.pop("DYNAMODB_ENDPOINT", None)

import tests.hide_live_services  # noqa: F401  (before anything loads settings)
import pytest
import boto3
from moto import mock_aws
from moto.core.config import DefaultConfig
from fastapi.testclient import TestClient

from tests.mock_data import (
    DYNAMODB_TABLE_SCHEMA,
    TEST_USER_EMAIL,
    SEEDED_EMAILS,
    set_up_bedrock,
    user_id_for,
)


#: Moto otherwise drops boto3's default session as each mock starts, and every test reloads the AWS service models.
#: The session holds no mocked data: that lives in moto's backends, which are still reset for each test.
KEEP_BOTO3_SESSION: DefaultConfig = {"core": {"reset_boto3_session": False}}


@pytest.fixture(autouse=True)
def fresh_vector_clients(monkeypatch):
    """The knowledge base service and the Pinecone client are kept for the process; one test's must not be another's."""
    monkeypatch.setattr("src.knowledge.service._service", None)
    monkeypatch.setattr("src.vectorstore.pinecone_client._pinecone_client", None)


@pytest.fixture(autouse=True)
def fresh_mcp_tool_lists():
    """The MCP service keeps each server's tool list for minutes; a test's fake server must not see another's."""
    from src.connectors.mcp import service

    service._listed_tools.clear()
    yield
    service._listed_tools.clear()


@pytest.fixture
def mock_aws_context():
    """Create a mocked AWS context for all tests."""
    from src.db import reset_dynamodb_connections
    from src.iam.principal import principal_cache

    reset_dynamodb_connections()
    # Ids are reused between tests (deterministic user and personal-account ids, versions from 1)
    principal_cache.clear()
    with mock_aws(config=KEEP_BOTO3_SESSION):
        yield
    reset_dynamodb_connections()


def _create_table():
    dynamodb = boto3.resource("dynamodb", region_name="us-east-1")
    return dynamodb.create_table(**DYNAMODB_TABLE_SCHEMA)


@pytest.fixture(scope="session")
def seeded_items() -> list[dict]:
    """What every test's table starts with, written through the services once per run: doing that for each test
    cost far more than copying the items.

    Owner tokens are only accepted for users that exist, and every user has their personal account, which requests
    act in when they don't name one. Each account has Bedrock set up, so it can create agents: only a provider an
    account has configured is offered (`without_bedrock` takes it away).
    """
    from src.accounts import AccountService, personal_account_id
    from src.db import reset_dynamodb_connections
    from src.identity import Identity, IdentityRepository

    reset_dynamodb_connections()
    with mock_aws(config=KEEP_BOTO3_SESSION):
        table = _create_table()
        for email in SEEDED_EMAILS:
            identity = IdentityRepository().create(
                Identity(email=email, name="Test User", user_id=user_id_for(email), email_verified=True)
            )
            AccountService().create_account(identity, "Personal", account_id=personal_account_id(identity.user_id))
            set_up_bedrock(personal_account_id(identity.user_id))
        items = table.scan()["Items"]
    reset_dynamodb_connections()
    return items


@pytest.fixture
def dynamodb_table(seeded_items, mock_aws_context):
    """A mocked DynamoDB table of the test's own, holding the seeded users and accounts."""
    table = _create_table()
    with table.batch_writer() as batch:
        for item in seeded_items:
            batch.put_item(Item=item)
    return table


@pytest.fixture
def without_bedrock(dynamodb_table):
    """The test user's account with no Bedrock set up."""
    from src.settings.repository import ProviderSettingsRepository
    from tests.mock_data import account_for

    ProviderSettingsRepository().delete(account_for(TEST_USER_EMAIL), "Bedrock")


@pytest.fixture
def agent_repository(dynamodb_table):
    """Create AgentRepository with mocked DynamoDB."""
    # Import here to ensure settings are loaded with test env vars
    from src.agents.repository import AgentRepository
    # Create new instance to ensure it uses the mock
    return AgentRepository()


@pytest.fixture
def conversation_repository(dynamodb_table):
    """Create ConversationRepository with mocked DynamoDB."""
    from src.conversations.repository import ConversationRepository
    return ConversationRepository()


@pytest.fixture
def automation_repository(dynamodb_table):
    """Create AutomationRepository with mocked DynamoDB."""
    from src.automations.repository import AutomationRepository
    return AutomationRepository()


@pytest.fixture
def team_account(dynamodb_table) -> str:
    """A shared account owned by the test user, who is its admin; the second seeded person is a plain member of it."""
    from src.accounts import AccountService, Member
    from src.iam.service import IamService
    from src.identity import IdentityRepository
    from tests.mock_data import TEST_USER_EMAIL_2

    created = AccountService().create_account(IdentityRepository().get(user_id_for(TEST_USER_EMAIL)), "Team")
    identity = IdentityRepository().find_by_email(TEST_USER_EMAIL_2)
    dynamodb_table.put_item(Item=Member(account_id=created.account_id, user_id=identity.user_id,
                                        email=TEST_USER_EMAIL_2, name=identity.name).to_dynamo_item())
    IamService().attach(created.account_id, user_id_for(TEST_USER_EMAIL), "member", identity.user_id, "MemberAccess")
    return created.account_id


@pytest.fixture
def test_client(dynamodb_table):
    """Create FastAPI test client with mocked DynamoDB."""
    from main import app
    return TestClient(app)


@pytest.fixture
def auth_headers():
    """Generate valid auth headers for testing."""
    import jwt
    from datetime import datetime, timedelta, timezone

    token = jwt.encode(
        {
            "aud": "owner",
            "sub": user_id_for(TEST_USER_EMAIL),
            "name": "Test User",
            "exp": datetime.now(timezone.utc) + timedelta(hours=1),
            "iat": datetime.now(timezone.utc),
        },
        "test-secret",
        algorithm="HS256",
    )
    return {"Authorization": f"Bearer {token}"}
