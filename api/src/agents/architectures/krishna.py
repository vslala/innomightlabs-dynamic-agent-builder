"""
The Krishna agent architecture, behind both `krishna-mini` and `krishna-memgpt`.

What an agent has switched on is its `KrishnaProfile`: core memory, knowledge bases, skills, MCP connections, images
and documents, each with its tools. With only documents on it is a plain conversation that can read its attachments.
"""

import logging
from collections.abc import Callable
from functools import partial
from typing import TYPE_CHECKING, Any, AsyncIterator

from src.agents.instructions import MacroContext, expand_instructions
from src.agents.krishna_profiles import KRISHNA_MEMGPT, KrishnaProfile
from src.agents.models import MemoryCapacityWarning
from src.agents.prompts import render_system_prompt
from src.agents.runtime_state import AgentTurnState
from src.agents.tool_execution import ToolExecutionRouter
from src.agents.turn_request import TurnRequest
from src.agents.tool_runtime import ToolCategory, build_default_tool_registry
from src.consent.gate import ConsentGate, McpTools, SkillActions
from src.agents.tool_runtime.families import ToolFamily, active_families, prompt_sections
from src.agents.tool_runtime.handlers import mcp_caller_for
from src.connectors.mcp.service import MCPConnectorService
from src.knowledge.access import readable_by_agent
from src.knowledge.repository import AgentKnowledgeBaseRepository, KnowledgeBaseRepository
from src.llm.events import SSEEvent
from src.llm.messages import ChatMessage
from src.memory import MemoryRepository
from src.memory.snapshot import CoreMemorySnapshot
from src.messages.models import Message
from src.messages.references import reference_tags, references_by_kind
from src.messages.repositories import MessageRepository
from src.skills.models import LoadedSkillRuntimeResponse
from src.skills.service import SkillRuntimeService
from src.tools.native import NativeToolHandler
from src.vision.context import index_images
from src.vision.policy import image_input_availability

from .krishna_memgpt_families import TOOL_FAMILIES
from .krishna_memgpt_prompt import build_krishna_memgpt_system_prompt
from .loop_architecture import LoopArchitecture, TurnPlan

if TYPE_CHECKING:
    from src.agents.models import Agent

log = logging.getLogger(__name__)

#: The system prompt of a profile with no memory
PLAIN_PROMPT_TEMPLATE = "krishna_mini_system_prompt.j2"


class KrishnaArchitecture(LoopArchitecture):
    def __init__(
        self,
        profile: KrishnaProfile = KRISHNA_MEMGPT,
        *,
        message_repository: MessageRepository | None = None,
    ):
        super().__init__(max_context_words=profile.max_context_words, message_repository=message_repository)
        self.profile = profile
        self.memory_repo = MemoryRepository()
        self.agent_kb_repo = AgentKnowledgeBaseRepository()
        self.kb_repo = KnowledgeBaseRepository()
        self.skill_runtime = SkillRuntimeService()
        self.mcp_connector_service = MCPConnectorService()
        self.tool_handler = NativeToolHandler(self.memory_repo, message_repo=self.message_repo)
        # The spec tables are module constants, so one registry serves every turn.
        self.tool_registry = build_default_tool_registry(
            skill_runtime=self.skill_runtime,
            native_tools=self.tool_handler,
            mcp_runtime=self.mcp_connector_service,
        )
        self.consent_gate = ConsentGate([SkillActions(self.skill_runtime), McpTools(self.mcp_connector_service)])

    @property
    def name(self) -> str:
        return self.profile.name

    async def _run_turn(self, request: TurnRequest) -> AsyncIterator[SSEEvent]:
        """Load what the profile has switched on, then run the turn."""
        agent, switched_on = request.agent, self.profile.tools
        state = AgentTurnState.for_turn(request)
        if ToolCategory.KNOWLEDGE in switched_on:
            state.linked_kb_ids = self._get_linked_kb_ids(agent)
        if ToolCategory.SKILL in switched_on:
            state.enabled_skills = self.skill_runtime.list_usable(agent.agent_id, request.actor_kind)
        state.instructions = expand_instructions(
            agent.agent_persona,
            MacroContext(agent.account_id, frozenset(skill.skill_id for skill in state.enabled_skills)),
        )
        if ToolCategory.MCP in switched_on:
            state.enabled_mcp_connections = self._mcp_connections_for(state)
            state.recent_mcp_tools = await self._recent_mcp_tools(state)

        async for event in self._drive(request, state, partial(self._plan, request, state)):
            yield event

    def _plan(self, request: TurnRequest, state: AgentTurnState, messages: list[Message]) -> TurnPlan:
        agent, switched_on = request.agent, self.profile.tools
        # Every image and reference in the conversation, not just the context window's: their tools can open any
        if ToolCategory.IMAGE in switched_on:
            state.images = index_images(messages)
            state.image_input_available = bool(state.images) and image_input_availability(agent).available
        if switched_on:
            state.references = references_by_kind(messages)
        history = self._history(request, state, messages, reference_tags(request.conversation, state.references))
        state.recent_skill_actions = self._recent_skill_actions(state, history)

        # The tool families this turn offers decide its tools, what may run, and their prompt sections
        families = [family for family in active_families(TOOL_FAMILIES, state) if family.category in switched_on]
        offered = {family.category for family in families}
        render: Callable[[], str]
        if self.profile.has_memory:
            render = partial(self._build_memory_prompt, agent, request.actor_id, state, families)
        else:
            render = partial(
                render_system_prompt,
                PLAIN_PROMPT_TEMPLATE,
                has_memory_tools=False,
                agent_persona=state.instructions,
                conversation_context=state.conversation_context,
                tool_sections=prompt_sections(families, state),
            )
        return TurnPlan(
            history=history,
            system_prompt=render(),
            refresh_prompt=render,
            tools=self.tool_registry.definitions_for_categories(offered),
            tool_router=ToolExecutionRouter(self.tool_registry, offered=offered, consent=self.consent_gate),
        )

    def _build_memory_prompt(
        self,
        agent: "Agent",
        actor_id: str,
        state: AgentTurnState,
        families: list[ToolFamily],
    ) -> str:
        """Render the system prompt from a fresh core-memory snapshot.

        Used for the first render and for every refresh after a memory write,
        so the two can never drift apart.
        """
        snapshot = self._load_core_memory_snapshot(agent.agent_id, actor_id)
        return build_krishna_memgpt_system_prompt(
            agent_persona=state.instructions,
            conversation_context=state.conversation_context,
            core_memory=snapshot,
            capacity_warnings=_capacity_warnings(snapshot) or None,
            tool_sections=prompt_sections(families, state),
        )

    def _recent_skill_actions(
        self,
        state: AgentTurnState,
        history: list[ChatMessage],
    ) -> list[LoadedSkillRuntimeResponse]:
        """Schemas of recently used skill actions, so the agent need not reload them.

        A history holding only this turn's message is a fresh session (new, or reset by
        the session timeout), which starts without them.
        """
        if not state.enabled_skills or len(history) <= 1:
            return []
        audit, _, _ = self.message_repo.find_audit_by_conversation(
            state.conversation_id,
            limit=self.skill_runtime.RECENT_AUDIT_WINDOW,
        )
        return self.skill_runtime.recent_actions(audit, state.enabled_skills)

    def _load_core_memory_snapshot(self, agent_id: str, user_id: str) -> CoreMemorySnapshot:
        """One consistent read of core memory, initialising the blocks if absent."""
        block_defs = self.memory_repo.get_block_definitions(agent_id, user_id)
        if not block_defs:
            self.memory_repo.initialize_default_blocks(agent_id, user_id)
            log.info("Initialized default memory blocks for agent %s", agent_id)
            block_defs = self.memory_repo.get_block_definitions(agent_id, user_id)

        return CoreMemorySnapshot.of(
            block_defs, self.memory_repo.get_all_core_memories(agent_id, user_id)
        )

    def _mcp_connections_for(self, state: AgentTurnState) -> list[Any]:
        """The owner gets every enabled connector; anyone else only what the owner shared with them."""
        try:
            return self.mcp_connector_service.list_agent_connections(
                account_id=state.account_id,
                agent_id=state.agent_id,
                actor_kind=state.actor_kind,
                enabled_only=True,
                verify_agent=False,
            )
        except Exception as exc:
            log.warning("Failed to load enabled MCP connectors for agent %s: %s", state.agent_id, exc)
            return []

    async def _recent_mcp_tools(self, state: AgentTurnState) -> list[dict[str, Any]]:
        """The MCP tools this agent used recently, for this caller, so the turn starts with their schemas loaded."""
        if not state.enabled_mcp_connections:
            return []
        try:
            return await self.mcp_connector_service.recent_runtime_tools(
                account_id=state.account_id, agent_id=state.agent_id, caller=mcp_caller_for(state)
            )
        except Exception as exc:
            log.warning("Failed to load recent MCP tools for agent %s: %s", state.agent_id, exc)
            return []

    def _get_linked_kb_ids(self, agent: "Agent") -> list[str]:
        """The linked knowledge bases the agent's owner can read, in its account. Nothing else is searched."""
        try:
            links = self.agent_kb_repo.find_kbs_for_agent(agent.agent_id)
            return [kb.kb_id for kb in readable_by_agent(agent, [link.kb_id for link in links], self.kb_repo)]
        except Exception as e:
            log.warning(f"Failed to load linked KBs for agent {agent.agent_id}: {e}")
            return []


def _capacity_warnings(snapshot: CoreMemorySnapshot) -> list[MemoryCapacityWarning]:
    """The prompt-facing shape of the snapshot's own capacity verdict."""
    return [
        MemoryCapacityWarning(
            block_name=block.block_name,
            word_count=block.word_count,
            word_limit=block.word_limit,
            percent=block.fill_percent,
        )
        for block in snapshot.nearing_capacity
    ]

