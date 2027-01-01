from ..db import get_dynamodb_resource
from boto3.dynamodb.conditions import Key
from datetime import datetime, timezone
from typing import Any, Optional
import logging

from pydantic import BaseModel, Field

from src.agents.models import Agent
from src.common import work_queue
from src.config import settings

log = logging.getLogger(__name__)

#: One marker per A2A-enabled agent (`src/common/work_queue.py`), so public discovery never scans the table.
A2A_DIRECTORY = "A2AAgent"


class AgentPage(BaseModel):
    items: list[Agent] = Field(default_factory=list)
    cursor: dict[str, Any] | None = None


class AgentRepository:
    """
    Repository for Agent entity using DynamoDB single table design.

    Key Structure:
        pk: Account#{account_id}   the account, which shares agents among its members
        sk: Agent#{agent_id}
        gsi2: Agent#{agent_id} / Agent   agent ids are global, so credentials, schedules and
              automations find an agent by id alone and act as its account and owner
        A2A-enabled agents also have a marker (gsi2_pk Work#A2AAgent) for public discovery

    Finding an agent is not authorizing its use: dashboard routes check the caller's permissions
    (`principal.require`), credentials are bound to the agent they were issued for.
    """

    GSI2_NAME = "gsi2"

    def __init__(self):
        self.dynamodb = get_dynamodb_resource()
        self.table = self.dynamodb.Table(settings.dynamodb_table)

    def save(self, agent: Agent) -> Agent:
        """Create or update; an update keeps the original created_at."""
        existing = self.find_in_account(agent.account_id, agent.agent_id)
        if existing:
            agent.created_at = existing.created_at
            agent.updated_at = datetime.now(timezone.utc)

        self.table.put_item(Item=agent.to_dynamo_item())
        if agent.is_agent2agent_enabled:
            work_queue.put_marker(
                self.table, A2A_DIRECTORY, agent.agent_id,
                target_pk=agent.pk, target_sk=agent.sk, queued_at=agent.created_at.isoformat(),
            )
        elif existing and existing.is_agent2agent_enabled:
            work_queue.delete_marker(self.table, A2A_DIRECTORY, agent.agent_id)
        log.info(f"Saved agent {agent.agent_id} in account {agent.account_id}")
        return agent

    def get(self, agent_id: str) -> Optional[Agent]:
        """The agent with this id, in whatever account. The index is eventually consistent: right after
        a write, read it in its account with `find_in_account`."""
        response = self.table.query(
            IndexName=self.GSI2_NAME,
            KeyConditionExpression=Key("gsi2_pk").eq(f"Agent#{agent_id}") & Key("gsi2_sk").eq("Agent"),
        )
        items = response.get("Items", [])
        return Agent.from_dynamo_item(items[0]) if items else None

    def find_in_account(self, account_id: str, agent_id: str) -> Optional[Agent]:
        item = self.table.get_item(Key={"pk": f"Account#{account_id}", "sk": f"Agent#{agent_id}"}).get("Item")
        return Agent.from_dynamo_item(item) if item else None

    def list_in_account(self, account_id: str) -> list[Agent]:
        """Every agent in the account, whoever owns it; callers filter to what the caller may see."""
        items: list[dict[str, Any]] = []
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(f"Account#{account_id}") & Key("sk").begins_with("Agent#"),
        }
        while True:
            response = self.table.query(**query)
            items.extend(response.get("Items", []))
            if "LastEvaluatedKey" not in response:
                break
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]
        return [Agent.from_dynamo_item(item) for item in items]

    def count_attached(self, agent_id: str) -> dict[str, int]:
        """How many knowledge bases, MCP connectors and skills hang off the agent. They all live in its own
        partition, told apart by sort-key prefix, so each is one COUNT query."""
        prefixes = {"knowledge_bases": "KnowledgeBase#", "connectors": "MCPConnection#", "skills": "Skill#"}
        counts: dict[str, int] = {}
        for name, prefix in prefixes.items():
            total = 0
            query: dict[str, Any] = {
                "KeyConditionExpression": Key("pk").eq(f"Agent#{agent_id}") & Key("sk").begins_with(prefix),
                "Select": "COUNT",
            }
            while True:
                response = self.table.query(**query)
                total += response["Count"]
                if "LastEvaluatedKey" not in response:
                    break
                query["ExclusiveStartKey"] = response["LastEvaluatedKey"]
            counts[name] = total
        return counts

    def list_owned(self, account_id: str, owner_id: str) -> list[Agent]:
        return [agent for agent in self.list_in_account(account_id) if agent.owner_id == owner_id]

    def find_by_name(self, account_id: str, owner_id: str, agent_name: str) -> Optional[Agent]:
        """Names are unique per owner within an account (creating an agent is idempotent on its name)."""
        return next((agent for agent in self.list_owned(account_id, owner_id) if agent.agent_name == agent_name), None)

    def delete(self, account_id: str, agent_id: str) -> bool:
        try:
            self.table.delete_item(Key={"pk": f"Account#{account_id}", "sk": f"Agent#{agent_id}"})
            work_queue.delete_marker(self.table, A2A_DIRECTORY, agent_id)
            log.info(f"Deleted agent {agent_id} from account {account_id}")
            return True
        except Exception as e:
            log.error(f"Failed to delete agent {agent_id}: {e}", exc_info=True)
            return False

    def list_agent2agent_enabled(
        self,
        *,
        limit: int = 50,
        cursor: Optional[dict] = None,
    ) -> AgentPage:
        """A page of the agents enabled for public Agent2Agent discovery, through their markers. A marker whose
        agent is gone or no longer enabled is deleted here."""
        markers, next_cursor = work_queue.page_markers(
            self.table, A2A_DIRECTORY, limit=max(1, min(limit, 100)), cursor=cursor
        )
        targets = work_queue.get_targets(self.dynamodb, self.table.name, markers)
        agents: list[Agent] = []
        for marker in markers:
            item = targets.get((marker["target_pk"], marker["target_sk"]))
            agent = Agent.from_dynamo_item(item) if item else None
            if agent is None or not agent.is_agent2agent_enabled:
                work_queue.delete_marker(self.table, A2A_DIRECTORY, marker["marker_id"])
                continue
            agents.append(agent)
        return AgentPage(items=agents, cursor=next_cursor)

    def find_agent2agent_enabled_by_id(self, agent_id: str) -> Optional[Agent]:
        """A single A2A-enabled agent by id: the gsi2 id lookup, not a scan."""
        agent = self.get(agent_id)
        return agent if agent and agent.is_agent2agent_enabled else None
