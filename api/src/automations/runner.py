"""Automation runner for manual/test execution."""

import asyncio
import logging
from contextlib import suppress
from copy import deepcopy
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Awaitable, Callable, TypeVar
from uuid import uuid4

from src.accounts.owner import Owner
from src.agents.access import owner_of, usable_agent
from src.agents.architectures import get_agent_architecture
from src.agents.repository import AgentRepository
from src.agents.turn_request import TurnRequest
from src.automations.models import (
    Automation,
    AutomationActionType,
    AutomationEdge,
    AutomationNode,
    AutomationNodeRunStatus,
    AutomationNodeType,
    AutomationRun,
    AutomationRunStatus,
    AutomationRunNodeResult,
    AutomationTrigger,
    AutomationTriggerType,
)
from src.automations.consent import AutomationConsentService
from src.automations.repository import AutomationRepository
from src.automations.run_state import (
    AUTOMATION_RUN_HEARTBEAT_INTERVAL_SECONDS,
    AutomationRunStateService,
)
from src.automations.errors import AutomationValidationError
from src.automations.event_log import StepEventLogStore, count_tool_calls, events_holder
from src.automations.service import AutomationGraph, AutomationService
from src.automations.smart_values import SmartValueResolver
from src.consent.models import ConsentScope
from src.conversations.models import AutomationConversation
from src.conversations.repository import ConversationRepository
from src.llm.events import capped_events, tool_call_events
from src.connectors.service import ConnectorService, get_connector_service
from src.skills.service import SkillService
from src.skills.service import get_skill_service
from src.skills.models import ActorKind

log = logging.getLogger(__name__)
T = TypeVar("T")


@dataclass(frozen=True)
class NodeExecutionContext:
    automation: Automation
    node: AutomationNode
    run: AutomationRun
    conversation: AutomationConversation
    owner: Owner
    started_at: datetime


NodeExecutor = Callable[[NodeExecutionContext], Awaitable[AutomationRunNodeResult]]


async def _await_with_heartbeat(
    awaitable: Awaitable[T],
    *,
    heartbeat: Callable[[], Any],
    interval_seconds: int = AUTOMATION_RUN_HEARTBEAT_INTERVAL_SECONDS,
) -> T:
    task = asyncio.ensure_future(awaitable)
    try:
        while True:
            try:
                return await asyncio.wait_for(asyncio.shield(task), timeout=interval_seconds)
            except asyncio.TimeoutError:
                try:
                    heartbeat()
                except Exception:
                    log.exception("Automation run heartbeat update failed")
    except asyncio.CancelledError:
        task.cancel()
        with suppress(asyncio.CancelledError):
            await task
        raise


class AutomationRunner:
    """Executes an automation graph in-process for manual/test runs."""

    def __init__(
        self,
        automation_repo: AutomationRepository | None = None,
        agent_repo: AgentRepository | None = None,
        conversation_repo: ConversationRepository | None = None,
        skill_service: SkillService | None = None,
        connector_service: ConnectorService | None = None,
        run_state: AutomationRunStateService | None = None,
        event_logs: StepEventLogStore | None = None,
    ):
        self.automation_repo = automation_repo or AutomationRepository()
        self.agent_repo = agent_repo or AgentRepository()
        self.conversation_repo = conversation_repo or ConversationRepository()
        self.skill_service = skill_service or get_skill_service()
        self.connector_service = connector_service or get_connector_service()
        self.run_state = run_state or AutomationRunStateService(self.automation_repo)
        self.event_logs = event_logs or StepEventLogStore()
        self.consent = AutomationConsentService(repo=self.automation_repo, skill_registry=self.skill_service.registry)
        self._node_executors: dict[AutomationNodeType, NodeExecutor] = {
            AutomationNodeType.START: self._execute_start_node,
            AutomationNodeType.CONDITION: self._execute_condition_node,
            AutomationNodeType.ACTION: self._execute_action_node,
        }
        self._action_executors: dict[str, NodeExecutor] = {
            AutomationActionType.INVOKE_AGENT.value: self._execute_agent_action,
            AutomationActionType.SKILL_ACTION.value: self._execute_skill_action,
        }

    async def run_test(
        self,
        graph: AutomationGraph,
        trigger_id: str | None,
        input_data: dict[str, Any],
        owner: Owner,
    ) -> AutomationRun:
        run = self.create_test_run(graph, trigger_id, input_data, owner)
        return await self.execute_run_graph(graph, run, owner)

    def create_test_run(
        self,
        graph: AutomationGraph,
        trigger_id: str | None,
        input_data: dict[str, Any],
        owner: Owner,
    ) -> AutomationRun:
        trigger = self._select_trigger(graph.triggers, trigger_id)
        return self._create_run(
            graph,
            owner,
            trigger_id=trigger.trigger_id if trigger else None,
            trigger_context={"type": trigger.type.value if trigger else AutomationTriggerType.MANUAL.value},
            input_data=input_data,
            title=f"Automation Run: {graph.automation.title}",
            description="Workflow execution",
        )

    def create_scheduled_run(
        self,
        graph: AutomationGraph,
        input_data: dict[str, Any],
        owner: Owner,
        schedule_id: str,
        trigger_id: str | None = None,
    ) -> AutomationRun:
        # The run enters at its schedule trigger's start node; without one it falls back to the manual trigger
        return self._create_run(
            graph,
            owner,
            trigger_id=trigger_id,
            trigger_context={"type": AutomationTriggerType.SCHEDULE.value, "trigger_id": trigger_id,
                             "schedule_id": schedule_id},
            input_data=input_data,
            title=f"Scheduled Automation Run: {graph.automation.title}",
            description="Scheduled workflow execution",
        )

    def create_lead_captured_run(
        self, graph: AutomationGraph, owner: Owner, trigger_id: str, lead: dict[str, Any], run_id: str
    ) -> AutomationRun:
        """Steps read the lead as `{{ trigger.lead.answers.email }}` and the like. The caller chooses `run_id`, so
        a lead whose event is handled twice still makes one run."""
        return self._create_run(
            graph,
            owner,
            run_id=run_id,
            trigger_id=trigger_id,
            trigger_context={"type": AutomationTriggerType.LEAD_CAPTURED.value, "lead": lead},
            input_data={},
            title=f"Lead captured: {graph.automation.title}",
            description="Started by a captured lead",
        )

    def _create_run(
        self,
        graph: AutomationGraph,
        owner: Owner,
        *,
        run_id: str | None = None,
        trigger_id: str | None,
        trigger_context: dict[str, Any],
        input_data: dict[str, Any],
        title: str,
        description: str,
    ) -> AutomationRun:
        run = AutomationRun(
            run_id=run_id or str(uuid4()),
            automation_id=graph.automation.automation_id,
            trigger_id=trigger_id,
            status=AutomationRunStatus.PENDING,
            context={
                "input": input_data,
                "trigger": {"trigger_id": trigger_id, **trigger_context},
                "nodes": {},
                "steps": {},
                "execution": {},
            },
            created_by=owner.user_id,
        )
        # The run's conversation is the automation owner's, in its account
        conversation = AutomationConversation(
            title=title,
            description=description,
            agent_id=self._first_agent_id(graph.nodes),
            account_id=owner.account_id,
            created_by=owner.user_id,
            automation_id=graph.automation.automation_id,
            automation_run_id=run.run_id,
        )
        saved_conversation = self.conversation_repo.save(conversation)
        run.conversation_id = saved_conversation.conversation_id
        return self.automation_repo.save_run(run)

    async def execute_run(self, run_id: str, owner: Owner) -> AutomationRun:
        run = self.automation_repo.find_run_by_id(run_id)
        if not run:
            raise AutomationValidationError("Run not found")
        if run.status in {
            AutomationRunStatus.SUCCEEDED,
            AutomationRunStatus.FAILED,
            AutomationRunStatus.CANCELLED,
        }:
            return run

        service = AutomationService(repo=self.automation_repo)
        graph = service.get_graph(run.automation_id, owner)
        service.validate_graph(graph.nodes, graph.edges, graph.triggers, owner)
        return await self.execute_run_graph(graph, run, owner)

    async def execute_run_graph(
        self,
        graph: AutomationGraph,
        run: AutomationRun,
        owner: Owner,
    ) -> AutomationRun:
        trigger = self._select_trigger(graph.triggers, run.trigger_id)
        if not run.conversation_id:
            raise AutomationValidationError("Run is missing conversation")

        conversation = self.conversation_repo.find_by_id(run.conversation_id, owner.member_pk)
        if not isinstance(conversation, AutomationConversation):
            raise AutomationValidationError("Run conversation not found")

        if run.status == AutomationRunStatus.PENDING:
            run = self.run_state.start(run)

        try:
            current_node_id = trigger.entry_node_id if trigger else self._default_start_node(graph.nodes).node_id
            node_by_id = {node.node_id: node for node in graph.nodes}
            outgoing = self._outgoing_edges(graph.edges)

            while True:
                node = node_by_id[current_node_id]
                run = self.run_state.heartbeat(run, current_node_id=node.node_id, node_started=True)
                if node.type == AutomationNodeType.FINAL:
                    self._store_context_node(run, node, "succeeded", {}, {})
                    return self.run_state.succeed(run)

                result = await self._execute_node(
                    automation=graph.automation,
                    node=node,
                    run=run,
                    conversation=conversation,
                    owner=owner,
                )
                result = self._move_events_to_log(result, owner)
                self.automation_repo.save_node_result(result)

                self._store_context_node(
                    run,
                    node,
                    result.status,
                    result.output,
                    result.message_ids,
                    result.error,
                )
                run = self.run_state.complete_node(run)

                if result.status == AutomationNodeRunStatus.FAILED:
                    error_edge = self._edge_for_label(outgoing.get(node.node_id, []), "error")
                    if error_edge:
                        current_node_id = error_edge.target_node_id
                        continue
                    return self.run_state.fail(run, result.error)

                next_label = self._next_label(node, run.context)
                edge = self._edge_for_label(outgoing.get(node.node_id, []), next_label)
                if not edge:
                    raise AutomationValidationError(
                        f"Node '{node.node_id}' has no '{next_label}' outgoing edge"
                    )
                current_node_id = edge.target_node_id
        except Exception as exc:
            return self.run_state.fail(run, str(exc))

    async def _execute_node(
        self,
        automation: Automation,
        node: AutomationNode,
        run: AutomationRun,
        conversation: AutomationConversation,
        owner: Owner,
    ) -> AutomationRunNodeResult:
        started_at = datetime.now(timezone.utc)
        executor = self._node_executors.get(node.type)
        if not executor:
            raise AutomationValidationError(f"Unsupported node type: {node.type}")
        return await executor(
            NodeExecutionContext(
                automation=automation,
                node=node,
                run=run,
                conversation=conversation,
                owner=owner,
                started_at=started_at,
            )
        )

    async def _execute_start_node(self, ctx: NodeExecutionContext) -> AutomationRunNodeResult:
        input_data = deepcopy(ctx.run.context.get("input", {}))
        return self._node_result(
            ctx,
            status=AutomationNodeRunStatus.SUCCEEDED,
            input_data=input_data,
            output=input_data,
        )

    async def _execute_condition_node(self, ctx: NodeExecutionContext) -> AutomationRunNodeResult:
        expression = ctx.node.config.get("expression", "")
        return self._node_result(
            ctx,
            status=AutomationNodeRunStatus.SUCCEEDED,
            input_data={"expression": expression},
            output={"result": self._evaluate_condition(expression, ctx.run.context)},
        )

    async def _execute_action_node(self, ctx: NodeExecutionContext) -> AutomationRunNodeResult:
        action_type = ctx.node.config.get("action_type")
        executor = self._action_executors.get(str(action_type))
        if executor:
            return await executor(ctx)
        return self._failed_node_result(
            ctx,
            input_data=ctx.node.config,
            error=f"Action type '{action_type}' is not implemented",
        )

    async def _execute_agent_action(self, ctx: NodeExecutionContext) -> AutomationRunNodeResult:
        node = ctx.node
        run = ctx.run
        owner = ctx.owner
        conversation = ctx.conversation

        agent_id = node.config["agent_id"]
        # The automation's owner may use their own agents and those shared with them; an agent runs as its owner
        agent = usable_agent(owner, agent_id, self.agent_repo)
        if not agent:
            return self._failed_node_result(
                ctx,
                input_data={"agent_id": agent_id},
                error="Agent not found",
            )

        prompt = self._render_template(node.config["prompt_template"], run.context)
        architecture = get_agent_architecture(agent.agent_architecture)
        consent = self.consent.consent_for(ctx.automation.automation_id, node)
        invocation = await _await_with_heartbeat(
            architecture.handle_message_buffered(
                TurnRequest(
                    agent=agent,
                    conversation=conversation,
                    user_message=prompt,
                    owner_email=owner_of(agent).email,
                    actor_email=owner.email,
                    actor_id=owner.email,
                    actor_kind=ActorKind.OWNER if agent.owner_id == owner.user_id else ActorKind.MEMBER,
                    # Nobody watches a run: the agent may take only what the owner allowed this step (or always allows)
                    consent_scope=ConsentScope.automation_step(
                        consent.granted_actions if consent else [],
                        f"automation:{ctx.automation.automation_id}/{node.node_id}",
                    ),
                ),
            ),
            heartbeat=lambda: self.run_state.heartbeat(run, current_node_id=node.node_id),
        )
        return self._node_result(
            ctx,
            status=(
                AutomationNodeRunStatus.SUCCEEDED
                if invocation.success
                else AutomationNodeRunStatus.FAILED
            ),
            input_data={"agent_id": agent_id, "prompt": prompt},
            output={
                "response_text": invocation.response_text,
                "events": tool_call_events(invocation.events),
            },
            error=invocation.error,
            message_ids={
                key: value
                for key, value in {
                    "user_message_id": invocation.user_message_id,
                    "assistant_message_id": invocation.assistant_message_id,
                }.items()
                if value
            },
        )

    async def _execute_skill_action(
        self,
        ctx: NodeExecutionContext,
    ) -> AutomationRunNodeResult:
        automation = ctx.automation
        node = ctx.node
        run = ctx.run
        conversation = ctx.conversation
        owner = ctx.owner
        installed_skill_id = str(node.config.get("installed_skill_id", "")).strip()
        skill_id = str(node.config.get("skill_id", "")).strip()
        action_name = str(node.config.get("action", "")).strip()
        raw_arguments = node.config.get("arguments", {})
        base_input = {"installed_skill_id": installed_skill_id, "skill_id": skill_id, "action": action_name}
        if not isinstance(raw_arguments, dict):
            return self._failed_node_result(
                ctx,
                input_data=node.config,
                error="skill_action arguments must be an object",
            )
        if not (installed_skill_id or skill_id) or not action_name:
            return self._failed_node_result(
                ctx,
                input_data=node.config,
                error="skill_action requires installed_skill_id or skill_id and action",
            )

        try:
            enabled = self.automation_repo.resolve_skill(
                automation.automation_id,
                installed_skill_id=installed_skill_id,
                skill_id=skill_id,
            )
        except ValueError as exc:
            return self._failed_node_result(ctx, input_data=base_input, error=str(exc))
        if not enabled or not enabled.enabled:
            return self._failed_node_result(
                ctx,
                input_data=base_input,
                error="Skill is not enabled for this automation",
            )

        loaded = self.skill_service.registry.get(enabled.skill_id)
        if not loaded:
            return self._failed_node_result(
                ctx,
                input_data=base_input,
                error="Skill is not available",
            )
        missing = self.connector_service.missing_required_connectors(loaded.manifest, owner.account_id)
        if missing:
            return self._failed_node_result(
                ctx,
                input_data=base_input,
                error="Missing connected connectors: " + ", ".join(missing),
            )

        arguments = self._render_smart_values(deepcopy(raw_arguments), run.context)
        # The owner's consent for this step as it is now, for an action that acts for them (or an agent step)
        consent = self.consent.consent_for(automation.automation_id, node)
        executed_input = {
            "installed_skill_id": enabled.installed_skill_id or enabled.skill_id,
            "skill_id": enabled.skill_id,
            "action": action_name,
            "arguments": arguments,
        }
        try:
            result = await _await_with_heartbeat(
                self.skill_service.registry.execute_action(
                    skill_id=enabled.skill_id,
                    action_name=action_name,
                    arguments=arguments,
                    config=self.automation_repo.get_skill_runtime_config(enabled),
                    context={
                        "owner_email": owner.email,
                        "actor_email": owner.email,
                        "actor_id": owner.email,
                        "account_id": owner.account_id,
                        "owner_id": owner.user_id,
                        "conversation_id": conversation.conversation_id,
                        "automation_id": automation.automation_id,
                        "automation_run_id": run.run_id,
                        "automation_node_id": node.node_id,
                        "orchestrator_type": "automation",
                        "orchestrator_id": automation.automation_id,
                        **(
                            {"consent_grant": consent.grant, "preconsented_actions": consent.granted_actions}
                            if consent
                            else {}
                        ),
                    },
                ),
                heartbeat=lambda: self.run_state.heartbeat(run, current_node_id=node.node_id),
            )
        except Exception as exc:
            return self._failed_node_result(ctx, input_data=executed_input, error=str(exc))

        return self._node_result(
            ctx,
            status=AutomationNodeRunStatus.SUCCEEDED,
            input_data=executed_input,
            output={
                **executed_input,
                "result": result,
            },
        )

    def _move_events_to_log(self, result: AutomationRunNodeResult, owner: Owner) -> AutomationRunNodeResult:
        """Take the invoked agent's tool-call events out of the step's output and keep them whole in S3, so the
        step's item and the run's context stay small (see `event_log.py`). If S3 is unavailable, a capped copy stays
        inline where the events were, which is how runs were recorded before."""
        output = deepcopy(result.output)
        holder = events_holder(output)
        if holder is None:
            return result
        events = holder.pop("events")
        if not events:
            return result.model_copy(update={"output": output})
        key = self.event_logs.save(owner, result.run_id, result.result_id, events)
        if key is None:
            holder["events"] = capped_events(events)
        return result.model_copy(
            update={"output": output, "event_log_key": key, "tool_call_count": count_tool_calls(events)}
        )

    def _node_result(
        self,
        ctx: NodeExecutionContext,
        *,
        status: AutomationNodeRunStatus,
        input_data: dict[str, Any],
        output: dict[str, Any] | None = None,
        error: str | None = None,
        message_ids: dict[str, str] | None = None,
    ) -> AutomationRunNodeResult:
        return AutomationRunNodeResult(
            run_id=ctx.run.run_id,
            automation_id=ctx.automation.automation_id,
            node_id=ctx.node.node_id,
            status=status,
            input=input_data,
            output=output or {},
            error=error,
            message_ids=message_ids or {},
            started_at=ctx.started_at,
            completed_at=datetime.now(timezone.utc),
        )

    def _failed_node_result(
        self,
        ctx: NodeExecutionContext,
        *,
        input_data: dict[str, Any],
        error: str,
    ) -> AutomationRunNodeResult:
        return self._node_result(
            ctx,
            status=AutomationNodeRunStatus.FAILED,
            input_data=input_data,
            error=error,
        )

    def _select_trigger(
        self, triggers: list[AutomationTrigger], trigger_id: str | None
    ) -> AutomationTrigger | None:
        if trigger_id:
            for trigger in triggers:
                if trigger.trigger_id == trigger_id:
                    return trigger
            raise AutomationValidationError("Trigger not found")
        manual = [
            trigger
            for trigger in triggers
            if trigger.type == AutomationTriggerType.MANUAL and trigger.enabled
        ]
        if manual:
            return manual[0]
        return triggers[0] if triggers else None

    def _default_start_node(self, nodes: list[AutomationNode]) -> AutomationNode:
        for node in nodes:
            if node.type == AutomationNodeType.START:
                return node
        raise AutomationValidationError("No start node found")

    def _first_agent_id(self, nodes: list[AutomationNode]) -> str:
        for node in nodes:
            if (
                node.type == AutomationNodeType.ACTION
                and node.config.get("action_type") == AutomationActionType.INVOKE_AGENT.value
            ):
                return str(node.config.get("agent_id", ""))
            if (
                node.type == AutomationNodeType.ACTION
                and node.config.get("action_type") == AutomationActionType.SKILL_ACTION.value
                and node.config.get("skill_id") == "agent_invocation"
            ):
                arguments = node.config.get("arguments")
                if isinstance(arguments, dict):
                    return str(arguments.get("agent_id", ""))
        return ""

    def _outgoing_edges(self, edges: list[AutomationEdge]) -> dict[str, list[AutomationEdge]]:
        outgoing: dict[str, list[AutomationEdge]] = {}
        for edge in edges:
            outgoing.setdefault(edge.source_node_id, []).append(edge)
        return outgoing

    def _edge_for_label(
        self, edges: list[AutomationEdge], label: str
    ) -> AutomationEdge | None:
        for edge in edges:
            if edge.label == label:
                return edge
        return None

    def _next_label(self, node: AutomationNode, context: dict[str, Any]) -> str:
        if node.type == AutomationNodeType.CONDITION:
            result = context.get("nodes", {}).get(node.node_id, {}).get("output", {}).get("result")
            label = node.config.get("true_label", "true") if result else node.config.get("false_label", "false")
            return str(label)
        return "next"

    def _store_context_node(
        self,
        run: AutomationRun,
        node: AutomationNode,
        status: AutomationNodeRunStatus | str,
        output: dict[str, Any],
        message_ids: dict[str, str],
        error: str | None = None,
    ) -> None:
        """Record a node result once, and index it by the node's smart-value alias.

        The alias entry holds a reference rather than a copy of the result. A run
        context has to fit in one DynamoDB item, and duplicating every node
        output under its alias doubled the largest thing in it.
        `SmartValueResolver` follows the reference, so `{{ steps.<alias>.… }}`
        resolves exactly as before.
        """
        run.context.setdefault("nodes", {})[node.node_id] = {
            "status": status.value if isinstance(status, AutomationNodeRunStatus) else status,
            "output": output,
            "message_ids": message_ids,
            "error": error,
        }
        execution = run.context.setdefault("execution", {})
        execution["last_node_id"] = node.node_id
        if node.alias:
            run.context.setdefault("steps", {})[node.alias] = {
                "node_id": node.node_id,
                "name": node.name,
                "type": node.type.value,
            }
            execution["last_step_alias"] = node.alias

    def _render_template(self, template: str, context: dict[str, Any]) -> str:
        return SmartValueResolver(context).render_template(template)

    def _render_smart_values(self, value: Any, context: dict[str, Any]) -> Any:
        return SmartValueResolver(context).render_value(value)

    def _evaluate_condition(self, expression: str, context: dict[str, Any]) -> bool:
        return SmartValueResolver(context).evaluate_condition(expression)
