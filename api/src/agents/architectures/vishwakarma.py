"""
Vishwakarma: the architecture behind Ila, InnomightLabs' solution builder.

Named after the divine architect. Where Krishna MemGPT is a general agent, Vishwakarma runs one workflow:
discover what the person wants (with forms), draft a blueprint, collect requirements, plan, build once
approved, and explain how to try it. It has no memory or knowledge tools; its tools are the builder's
(book, forms, plan, apply, status).

What Ila can build is a book (`blueprints/book.py`): her prompt carries its index, the blueprint rules and the
draft, and only the pages she has opened in the last few turns (`page_retention_turns`). So a new resource kind or
skill adds a page, not prompt weight. What the person already has is in the book too, under Your account
(`blueprints/account_pages.py`), read from the account only when she opens a page.

It is not in the architecture factory, so no agent can be created with it. The builder module creates
it explicitly. See docs/LLD-solution-blueprints.md.
"""

import logging
from functools import partial
from typing import AsyncIterator, Optional

from src.agents.runtime_state import AgentTurnState
from src.agents.tool_execution import ToolExecutionRouter
from src.agents.tool_runtime import ToolCategory, ToolRegistry
from src.agents.turn_request import TurnRequest
from src.agents.book import Book, pages_in_view
from src.blueprints.book import blueprint_book
from src.builder.models import BuilderSession
from src.builder.repository import BuilderSessionRepository
from src.builder.requirements import absorb_answers
from src.builder.tools import build_builder_tool_registry
from src.config import settings
from src.llm.events import SSEEvent
from src.messages.models import Message
from src.messages.repositories import MessageRepository
from src.settings.repository import ProviderSettingsRepository
from src.skills.service import SkillService

from .loop_architecture import LoopArchitecture, TurnPlan
from .vishwakarma_prompt import build_vishwakarma_system_prompt

log = logging.getLogger(__name__)

ARCHITECTURE_NAME = "vishwakarma"
#: Ila is offered only her builder tools, and only they may run.
BUILDER_TOOLS = {ToolCategory.BUILDER}


class VishwakarmaArchitecture(LoopArchitecture):
    def __init__(
        self,
        max_context_words: int = 8000,
        *,
        message_repository: Optional[MessageRepository] = None,
        session_repository: Optional[BuilderSessionRepository] = None,
        tool_registry: Optional[ToolRegistry] = None,
        provider_settings_repository: Optional[ProviderSettingsRepository] = None,
        skill_service: Optional[SkillService] = None,
        page_retention_turns: Optional[int] = None,
    ):
        super().__init__(
            max_context_words=max_context_words,
            message_repository=message_repository,
            provider_settings_repository=provider_settings_repository,
        )
        self.sessions = session_repository or BuilderSessionRepository()
        self.tool_registry = tool_registry or build_builder_tool_registry()
        self.skill_service = skill_service or SkillService()
        self._page_retention_turns = page_retention_turns

    @property
    def page_retention_turns(self) -> int:
        """Read at use, so the setting can be changed while trying different values."""
        if self._page_retention_turns is not None:
            return self._page_retention_turns
        return settings.ila_page_retention_turns

    @property
    def name(self) -> str:
        return ARCHITECTURE_NAME

    async def _run_turn(self, request: TurnRequest) -> AsyncIterator[SSEEvent]:
        # Preflight: the session this conversation builds in.
        session = self.sessions.find(request.agent.owner_partition, request.conversation.conversation_id)
        if session is None:
            raise ValueError("This conversation isn't a building session.")
        # A new turn: pages opened too long ago leave the prompt.
        session.turn += 1
        in_view = set(pages_in_view(session.opened_pages, session.turn, self.page_retention_turns))
        session.opened_pages = {page_id: at for page_id, at in session.opened_pages.items() if page_id in in_view}
        # The person's answer to what the system asked (a skill's settings) goes into the draft here, before Ila sees
        # the turn.
        absorb_answers(session, request.user_message)
        self.sessions.save(session)

        state = AgentTurnState.for_turn(request)
        async for event in self._drive(request, state, partial(self._plan, request, state, session)):
            yield event

    def _plan(
        self, request: TurnRequest, state: AgentTurnState, session: BuilderSession, messages: list[Message]
    ) -> TurnPlan:
        """The book's index and open pages, the rules and the draft, with only the builder's tools."""
        conversation = request.conversation

        def refresh_prompt() -> str:
            # Opening pages, planning or building changed what the prompt shows. A new book too: what it read
            # from the account may have changed, if this was a build.
            current = self.sessions.find(request.agent.owner_partition, conversation.conversation_id) or session
            return self._prompt(self._book(state), current, conversation.context)

        return TurnPlan(
            history=self._history(request, state, messages),
            system_prompt=self._prompt(self._book(state), session, conversation.context),
            refresh_prompt=refresh_prompt,
            tools=self.tool_registry.definitions_for_categories(BUILDER_TOOLS),
            tool_router=ToolExecutionRouter(self.tool_registry, offered=BUILDER_TOOLS),
            notice="Thinking about your build...",
        )

    def _book(self, state: AgentTurnState) -> Book:
        """The book for the person building: which skills they can use, and their account's pages."""
        ready = {
            item.skill_id: item.available and item.oauth_connected is not False
            for item in self.skill_service.list_catalog(state.owner.account_id)
        }
        return blueprint_book(ready=ready, owner=state.owner)

    def _prompt(self, book: Book, session: BuilderSession, conversation_context: str | None) -> str:
        return build_vishwakarma_system_prompt(
            book=book,
            session=session,
            retention=self.page_retention_turns,
            conversation_context=conversation_context,
        )
