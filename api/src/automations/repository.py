"""Repository for automation entities using the project single-table pattern."""

import base64
import json
import logging
from collections.abc import Iterator
from datetime import datetime, timezone
from typing import Any, Optional, Tuple

from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

from src.automations.models import (
    Automation,
    AutomationConsent,
    AutomationEdge,
    AutomationNode,
    AutomationRun,
    AutomationRunNodeResult,
    AutomationSkill,
    AutomationStatus,
    AutomationTrigger,
    PurgedRun,
)
from src.config import settings
from src.crypto import decrypt
from src.db import get_dynamodb_resource
from src.common.pagination import decode_cursor

log = logging.getLogger(__name__)

#: One per automation: how many of its runs retention has ever removed
PURGED_COUNT_SK = "PurgedRunCount"


class AutomationRepository:
    """DynamoDB access for automations, graphs, triggers, and runs."""

    def __init__(self):
        self.dynamodb = get_dynamodb_resource()
        self.table = self.dynamodb.Table(settings.dynamodb_table)

    def save_automation(self, automation: Automation) -> Automation:
        existing = self.find_in_account(automation.account_id, automation.automation_id)
        if existing:
            automation.created_at = existing.created_at
            automation.updated_at = datetime.now(timezone.utc)
            automation.version = existing.version + 1
        self.table.put_item(Item=automation.to_dynamo_item())
        log.info("Saved automation %s in account %s", automation.automation_id, automation.account_id)
        return automation

    def find_in_account(self, account_id: str, automation_id: str) -> Optional[Automation]:
        """Finding an automation is not authorizing its use: routes check the caller
        (`src/automations/access.py`)."""
        response = self.table.get_item(
            Key={"pk": f"Account#{account_id}", "sk": f"Automation#{automation_id}"}
        )
        item = response.get("Item")
        if not item:
            return None
        return Automation.from_dynamo_item(item)

    def list_in_account(self, account_id: str, include_deleted: bool = False) -> list[Automation]:
        """Every automation in the account, whoever owns it, newest first."""
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(f"Account#{account_id}") & Key("sk").begins_with("Automation#")
        }
        items: list[dict[str, Any]] = []
        while True:
            response = self.table.query(**query)
            items.extend(response.get("Items", []))
            if "LastEvaluatedKey" not in response:
                break
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]
        automations = [
            Automation.from_dynamo_item(item)
            for item in items
            if item.get("entity_type") == "Automation"
        ]
        if not include_deleted:
            automations = [
                automation for automation in automations if automation.status != AutomationStatus.DELETED
            ]
        automations.sort(key=lambda automation: automation.created_at, reverse=True)
        return automations

    def list_owned(self, account_id: str, owner_id: str, include_deleted: bool = False) -> list[Automation]:
        return [a for a in self.list_in_account(account_id, include_deleted) if a.owner_id == owner_id]

    def soft_delete_automation(self, account_id: str, automation_id: str) -> bool:
        try:
            self.table.update_item(
                Key={"pk": f"Account#{account_id}", "sk": f"Automation#{automation_id}"},
                UpdateExpression="SET #status = :status, updated_at = :updated_at",
                ExpressionAttributeNames={"#status": "status"},
                ExpressionAttributeValues={
                    ":status": AutomationStatus.DELETED.value,
                    ":updated_at": datetime.now(timezone.utc).isoformat(),
                },
            )
            return True
        except Exception:
            log.exception("Failed to soft delete automation %s", automation_id)
            return False

    def save_node(self, node: AutomationNode) -> AutomationNode:
        existing = self.find_node(node.automation_id, node.node_id)
        if existing:
            node.created_at = existing.created_at
            node.updated_at = datetime.now(timezone.utc)
        self.table.put_item(Item=node.to_dynamo_item())
        return node

    def save_edge(self, edge: AutomationEdge) -> AutomationEdge:
        existing = self.find_edge(edge.automation_id, edge.edge_id)
        if existing:
            edge.created_at = existing.created_at
            edge.updated_at = datetime.now(timezone.utc)
        self.table.put_item(Item=edge.to_dynamo_item())
        return edge

    def save_trigger(self, trigger: AutomationTrigger) -> AutomationTrigger:
        existing = self.find_trigger(trigger.automation_id, trigger.trigger_id)
        if existing:
            trigger.created_at = existing.created_at
            trigger.updated_at = datetime.now(timezone.utc)
        self.table.put_item(Item=trigger.to_dynamo_item())
        return trigger

    def find_node(self, automation_id: str, node_id: str) -> Optional[AutomationNode]:
        response = self.table.get_item(
            Key={"pk": f"Automation#{automation_id}", "sk": f"Node#{node_id}"}
        )
        item = response.get("Item")
        return AutomationNode.from_dynamo_item(item) if item else None

    def find_edge(self, automation_id: str, edge_id: str) -> Optional[AutomationEdge]:
        response = self.table.get_item(
            Key={"pk": f"Automation#{automation_id}", "sk": f"Edge#{edge_id}"}
        )
        item = response.get("Item")
        return AutomationEdge.from_dynamo_item(item) if item else None

    def find_trigger(self, automation_id: str, trigger_id: str) -> Optional[AutomationTrigger]:
        response = self.table.get_item(
            Key={"pk": f"Automation#{automation_id}", "sk": f"Trigger#{trigger_id}"}
        )
        item = response.get("Item")
        return AutomationTrigger.from_dynamo_item(item) if item else None

    def list_triggers(self, automation_id: str) -> list[AutomationTrigger]:
        triggers = [AutomationTrigger.from_dynamo_item(item) for item in self._items(automation_id, "Trigger#")]
        triggers.sort(key=lambda trigger: trigger.created_at)
        return triggers

    def get_graph(
        self, automation_id: str
    ) -> tuple[list[AutomationNode], list[AutomationEdge], list[AutomationTrigger]]:
        """The automation's definition. It asks for the three graph prefixes only: the partition also holds every
        run (each with its whole context), the skills, consents and schedule lookups, and none of them is the graph."""
        nodes = [AutomationNode.from_dynamo_item(item) for item in self._items(automation_id, "Node#")]
        edges = [AutomationEdge.from_dynamo_item(item) for item in self._items(automation_id, "Edge#")]
        nodes.sort(key=lambda node: node.created_at)
        edges.sort(key=lambda edge: edge.created_at)
        return nodes, edges, self.list_triggers(automation_id)

    def _items(self, automation_id: str, sort_key_prefix: str) -> list[dict[str, Any]]:
        """Every item in the automation's partition whose sort key starts with the prefix, all pages."""
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(f"Automation#{automation_id}")
            & Key("sk").begins_with(sort_key_prefix)
        }
        items: list[dict[str, Any]] = []
        while True:
            response = self.table.query(**query)
            items.extend(response.get("Items", []))
            if "LastEvaluatedKey" not in response:
                return items
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]

    def save_graph(
        self,
        automation_id: str,
        nodes: list[AutomationNode],
        edges: list[AutomationEdge],
        triggers: list[AutomationTrigger],
    ) -> None:
        existing_nodes, existing_edges, existing_triggers = self.get_graph(automation_id)
        new_node_ids = {node.node_id for node in nodes}
        new_edge_ids = {edge.edge_id for edge in edges}
        new_trigger_ids = {trigger.trigger_id for trigger in triggers}

        with self.table.batch_writer() as batch:
            for node in existing_nodes:
                if node.node_id not in new_node_ids:
                    batch.delete_item(Key={"pk": node.pk, "sk": node.sk})
            for edge in existing_edges:
                if edge.edge_id not in new_edge_ids:
                    batch.delete_item(Key={"pk": edge.pk, "sk": edge.sk})
            for trigger in existing_triggers:
                if trigger.trigger_id not in new_trigger_ids:
                    batch.delete_item(Key={"pk": trigger.pk, "sk": trigger.sk})
            for node in nodes:
                batch.put_item(Item=node.to_dynamo_item())
            for edge in edges:
                batch.put_item(Item=edge.to_dynamo_item())
            for trigger in triggers:
                batch.put_item(Item=trigger.to_dynamo_item())

    def delete_node(self, automation_id: str, node_id: str) -> None:
        self.table.delete_item(Key={"pk": f"Automation#{automation_id}", "sk": f"Node#{node_id}"})

    def delete_edge(self, automation_id: str, edge_id: str) -> None:
        self.table.delete_item(Key={"pk": f"Automation#{automation_id}", "sk": f"Edge#{edge_id}"})

    def delete_trigger(self, automation_id: str, trigger_id: str) -> None:
        self.table.delete_item(
            Key={"pk": f"Automation#{automation_id}", "sk": f"Trigger#{trigger_id}"}
        )

    def save_run(self, run: AutomationRun) -> AutomationRun:
        self.table.put_item(Item=run.to_dynamo_item())
        self.table.put_item(Item=run.to_lookup_item())
        return run

    def find_runs_by_automation(
        self, automation_id: str, limit: int = 20, cursor: Optional[str] = None
    ) -> Tuple[list[AutomationRun], Optional[str], bool]:
        query_params = {
            "KeyConditionExpression": Key("pk").eq(f"Automation#{automation_id}")
            & Key("sk").begins_with("Run#"),
            "Limit": limit,
            "ScanIndexForward": False,
        }
        if cursor:
            query_params["ExclusiveStartKey"] = decode_cursor(cursor)
        response = self.table.query(**query_params)
        runs = [AutomationRun.from_dynamo_item(item) for item in response.get("Items", [])]
        last_key = response.get("LastEvaluatedKey")
        next_cursor = (
            base64.b64encode(json.dumps(last_key).encode("utf-8")).decode("utf-8")
            if last_key
            else None
        )
        return runs, next_cursor, last_key is not None

    def iter_runs_created_before(self, automation_id: str, cutoff: datetime) -> Iterator[AutomationRun]:
        """The automation's runs created before the UTC `cutoff`, oldest first, without their `context` (which can
        approach 400 KB). For deciding what to delete: saving one back would erase what wasn't read."""
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(f"Automation#{automation_id}")
            & Key("sk").between("Run#", f"Run#{cutoff.isoformat()}"),
            "ProjectionExpression": (
                "run_id, automation_id, conversation_id, #status, created_by, created_at, completed_at, "
                "last_heartbeat_at, heartbeat_timeout_seconds"
            ),
            "ExpressionAttributeNames": {"#status": "status"},
        }
        while True:
            response = self.table.query(**query)
            for item in response.get("Items", []):
                yield AutomationRun.from_dynamo_item(item)
            if "LastEvaluatedKey" not in response:
                return
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]

    def purge_run(self, run: AutomationRun, purged_at: datetime) -> None:
        """Deletes the run's step results and lookup copy, then swaps the run itself for a reference and counts it,
        in one transaction: while its item exists the run is still listed and can be purged again, and once it's gone
        it has been counted exactly once."""
        query: dict[str, Any] = {
            "KeyConditionExpression": Key("pk").eq(run.lookup_pk),
            "ProjectionExpression": "pk, sk",
        }
        with self.table.batch_writer() as batch:
            while True:
                response = self.table.query(**query)
                for item in response.get("Items", []):
                    batch.delete_item(Key={"pk": item["pk"], "sk": item["sk"]})
                if "LastEvaluatedKey" not in response:
                    break
                query["ExclusiveStartKey"] = response["LastEvaluatedKey"]

        reference = PurgedRun(
            run_id=run.run_id,
            automation_id=run.automation_id,
            status=run.status,
            created_at=run.created_at,
            completed_at=run.completed_at,
            purged_at=purged_at,
        )
        table = self.table.name
        try:
            self.table.meta.client.transact_write_items(TransactItems=[
                {"Delete": {
                    "TableName": table,
                    "Key": {"pk": run.pk, "sk": run.sk},
                    "ConditionExpression": "attribute_exists(pk)",
                }},
                {"Put": {"TableName": table, "Item": reference.to_dynamo_item()}},
                {"Update": {
                    "TableName": table,
                    "Key": {"pk": run.pk, "sk": PURGED_COUNT_SK},
                    "UpdateExpression": "ADD removed :one",
                    "ExpressionAttributeValues": {":one": 1},
                }},
            ])
        except ClientError as error:
            reasons = error.response.get("CancellationReasons") or [{}]
            # The run is already gone: whoever removed it counted it
            if reasons[0].get("Code") != "ConditionalCheckFailed":
                raise

    def count_purged_runs(self, automation_id: str, since: datetime) -> int:
        """How many of the automation's runs were removed from the UTC `since` on."""
        query: dict[str, Any] = {
            # "$" sorts just after "#", so the range ends with the last reference and leaves out the count item
            "KeyConditionExpression": Key("pk").eq(f"Automation#{automation_id}")
            & Key("sk").between(f"PurgedRun#{since.isoformat()}", "PurgedRun$"),
            "Select": "COUNT",
        }
        count = 0
        while True:
            response = self.table.query(**query)
            count += int(response["Count"])
            if "LastEvaluatedKey" not in response:
                return count
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]

    def total_purged_runs(self, automation_id: str) -> int:
        item = self.table.get_item(Key={"pk": f"Automation#{automation_id}", "sk": PURGED_COUNT_SK}).get("Item")
        return int(str(item["removed"])) if item else 0

    def find_run_by_id(self, run_id: str) -> Optional[AutomationRun]:
        """The run with this id. Callers check it belongs to the automation they authorized."""
        lookup = self.table.get_item(Key={"pk": f"AutomationRun#{run_id}", "sk": "Run"}).get("Item")
        if not lookup:
            return None
        response = self.table.get_item(
            Key={
                "pk": f"Automation#{lookup['automation_id']}",
                "sk": f"Run#{lookup['created_at']}#{run_id}",
            }
        )
        item = response.get("Item")
        return AutomationRun.from_dynamo_item(item) if item else None

    def save_node_result(self, result: AutomationRunNodeResult) -> AutomationRunNodeResult:
        self.table.put_item(Item=result.to_dynamo_item())
        return result

    def find_node_results(self, run_id: str) -> list[AutomationRunNodeResult]:
        response = self.table.query(
            KeyConditionExpression=Key("pk").eq(f"AutomationRun#{run_id}")
            & Key("sk").begins_with("NodeResult#")
        )
        results = [
            AutomationRunNodeResult.from_dynamo_item(item)
            for item in response.get("Items", [])
        ]
        results.sort(key=lambda result: result.started_at)
        return results

    def save_skill(self, skill: AutomationSkill) -> AutomationSkill:
        existing = self.find_skill(skill.automation_id, skill.installed_skill_id or skill.skill_id)
        if existing:
            skill.enabled_at = existing.enabled_at
            skill.updated_at = datetime.now(timezone.utc)
        self.table.put_item(Item=skill.to_dynamo_item())
        return skill

    def find_skill(self, automation_id: str, installed_skill_id: str) -> Optional[AutomationSkill]:
        response = self.table.get_item(
            Key={"pk": f"Automation#{automation_id}", "sk": f"Skill#{installed_skill_id}"}
        )
        item = response.get("Item")
        return AutomationSkill.from_dynamo_item(item) if item else None

    def find_consent(self, automation_id: str, node_id: str) -> Optional[AutomationConsent]:
        item = self.table.get_item(Key={"pk": f"Automation#{automation_id}", "sk": f"Consent#{node_id}"}).get("Item")
        return AutomationConsent.from_dynamo_item(item) if item else None

    def save_consent(self, consent: AutomationConsent) -> AutomationConsent:
        self.table.put_item(Item=consent.to_dynamo_item())
        return consent

    def delete_consent(self, automation_id: str, node_id: str) -> None:
        self.table.delete_item(Key={"pk": f"Automation#{automation_id}", "sk": f"Consent#{node_id}"})

    def resolve_skill(self, automation_id: str, *, installed_skill_id: str, skill_id: str) -> Optional[AutomationSkill]:
        """The install a step names: by its installed id, else the one install of its skill (ambiguous is an error)."""
        if installed_skill_id:
            installed = self.find_skill(automation_id, installed_skill_id)
            if installed:
                return installed

        if not skill_id:
            return None

        installed = self.find_skill(automation_id, skill_id)
        if installed:
            return installed

        matches = [item for item in self.list_skills(automation_id) if item.skill_id == skill_id]
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            raise ValueError(f"Skill '{skill_id}' has multiple installed instances. Use installed_skill_id.")
        return None

    def list_skills(self, automation_id: str) -> list[AutomationSkill]:
        response = self.table.query(
            KeyConditionExpression=Key("pk").eq(f"Automation#{automation_id}")
            & Key("sk").begins_with("Skill#")
        )
        skills = [
            AutomationSkill.from_dynamo_item(item)
            for item in response.get("Items", [])
            if item.get("entity_type") == "AutomationSkill"
        ]
        skills.sort(key=lambda item: item.enabled_at)
        return skills

    def delete_skill(self, automation_id: str, installed_skill_id: str) -> bool:
        try:
            self.table.delete_item(
                Key={"pk": f"Automation#{automation_id}", "sk": f"Skill#{installed_skill_id}"}
            )
            return True
        except Exception:
            log.exception("Failed deleting automation skill %s/%s", automation_id, installed_skill_id)
            return False

    def get_skill_runtime_config(self, skill: AutomationSkill) -> dict:
        config = dict(skill.config)
        if not skill.encrypted_secrets:
            return config
        secrets = json.loads(decrypt(skill.encrypted_secrets))
        if isinstance(secrets, dict):
            config.update(secrets)
        return config
