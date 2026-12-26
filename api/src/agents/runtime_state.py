"""Who is speaking in a turn, what they asked, and what the architecture loaded for them.

Provider credentials are not here: the provider session owns them, so a tool can never reach them.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any

from src.accounts.owner import Owner
from src.consent.models import ConsentScope
from src.messages.models import Attachment, MessageReference
from src.skills.models import ActorKind, AgentSkill, LoadedSkillRuntimeResponse
from src.vision.models import ImageRef

if TYPE_CHECKING:
    from src.agents.turn_request import TurnRequest
    from src.connectors.mcp.models import AgentMCPConnectionResponse


@dataclass
class AgentTurnState:
    owner_email: str
    actor_email: str
    actor_id: str
    actor_kind: ActorKind
    conversation_id: str
    agent_id: str
    model_name: str

    user_message: str
    user_message_id: str | None = None
    attachments: list[Attachment] = field(default_factory=list)
    #: Public API secret key this turn runs under; token usage is also counted against it.
    api_key_id: str | None = None
    #: The conversation's standing context, rendered into every system prompt of the turn.
    conversation_context: str | None = None
    #: The agent's account and owner: the member the turn runs as (`owner_email` is theirs too)
    account_id: str = ""
    owner_id: str = ""
    #: Who is there to approve an action that needs consent: the person in a chat, an automation step's grants, nobody.
    consent_scope: ConsentScope = field(default_factory=ConsentScope.interactive)

    @classmethod
    def for_turn(cls, request: "TurnRequest") -> "AgentTurnState":
        """The state a turn starts with, before its architecture loads anything."""
        agent, conversation = request.agent, request.conversation
        return cls(
            owner_email=request.owner_email,
            actor_email=request.actor_email,
            actor_id=request.actor_id,
            actor_kind=request.actor_kind,
            conversation_id=conversation.conversation_id,
            agent_id=agent.agent_id,
            model_name=agent.agent_model or "",
            user_message=request.user_message,
            attachments=request.attachments,
            api_key_id=request.api_key_id,
            conversation_context=conversation.context,
            account_id=agent.account_id,
            owner_id=agent.owner_id,
            consent_scope=request.consent_scope,
        )

    @property
    def owner(self) -> Owner:
        return Owner(account_id=self.account_id, user_id=self.owner_id, email=self.owner_email)

    # Enrichment (populated during preflight)
    linked_kb_ids: list[str] = field(default_factory=list)
    enabled_skills: list[AgentSkill] = field(default_factory=list)
    #: The agent's instructions with their macros expanded (`agents/instructions.py`), once for the whole turn
    instructions: str = ""
    #: Skill actions used recently in this conversation, whose schemas stay in the prompt.
    recent_skill_actions: list[LoadedSkillRuntimeResponse] = field(default_factory=list)
    enabled_mcp_connections: list["AgentMCPConnectionResponse"] = field(default_factory=list)
    #: MCP tools this agent called recently that the caller may use, whole with their `mcp_id`: loaded into the prompt.
    recent_mcp_tools: list[dict[str, Any]] = field(default_factory=list)
    #: Every image the user sent in this conversation, by id: what `read_image` may open.
    images: dict[str, ImageRef] = field(default_factory=dict)
    #: Whether this turn may offer `read_image`: the conversation has an image and the account allows reading it.
    image_input_available: bool = False
    #: Every reference the conversation's messages hold, by kind: what turns tool families on.
    references: dict[str, list[MessageReference]] = field(default_factory=dict)
