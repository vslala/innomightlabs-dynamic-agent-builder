"""One turn's inputs: everything an architecture is given to answer one message."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import TYPE_CHECKING

from src.consent.models import ConsentScope
from src.messages.models import Attachment, ImageAttachment, MessageReference
from src.skills.models import ActorKind

if TYPE_CHECKING:
    from src.agents.agentic_loop import TurnResume
    from src.agents.models import Agent
    from src.conversations.models import Conversation


@dataclass(frozen=True)
class TurnRequest:
    agent: "Agent"
    conversation: "Conversation"
    user_message: str
    #: The agent owner's email: the tenant the turn runs in, whose provider settings and connections it uses
    owner_email: str
    #: Who is speaking; `actor_id` scopes their memory
    actor_email: str
    actor_id: str
    #: Who they are to the agent, which decides the tools they get
    actor_kind: ActorKind
    attachments: list[Attachment] = field(default_factory=list)
    #: Images sent with the message, already uploaded (read through `read_image`; see src/vision)
    images: list[ImageAttachment] = field(default_factory=list)
    #: What the message points at, already attached by their kinds (see src/messages/references.py)
    references: list[MessageReference] = field(default_factory=list)
    #: The public API secret key the turn runs under, if any (usage attribution)
    api_key_id: str | None = None
    #: Who can approve an action that needs consent; the person in this chat by default
    consent_scope: ConsentScope = field(default_factory=ConsentScope.interactive)
    #: Carry on a turn that paused for the person's decision; `user_message` is then that decision
    resume: "TurnResume | None" = None
