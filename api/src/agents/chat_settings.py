"""What one chat can set over its agent's own settings, served as the form the chatbox renders.

Only the agent's owner is offered anything: the chat runs on the account's provider key, and a higher reasoning effort
costs more.
"""

from __future__ import annotations

from src.accounts.owner import Owner
from src.agents.models import Agent
from src.conversations.models import Conversation, ReasoningChoice
from src.conversations.repository import ConversationRepository
from src.form_models import Form, FormInput, FormInputType, SelectOption
from src.form_options import FormOptionsContext, effort_label, model_reasoning_efforts


def chat_settings_form(agent: Agent, caller: Owner, conversation: Conversation | None) -> Form:
    """The settings the caller has in this chat, or in a new one with the agent. No inputs when there is no choice."""
    efforts = _offered_efforts(agent, caller)
    chosen = conversation.reasoning_effort_for(agent.agent_provider, agent.agent_model) if conversation else None
    own = agent.agent_reasoning_effort
    default = f"Default effort ({effort_label(own)})" if own else "Default effort"
    reasoning = FormInput(
        label="Reasoning effort",
        name="reasoning_effort",
        input_type=FormInputType.SELECT,
        options=[
            SelectOption(value="default", label=default),
            *(SelectOption(value=effort, label=f"{effort_label(effort)} effort") for effort in efforts),
        ],
        value=chosen if chosen in efforts else "default",
    )
    conversation_id = conversation.conversation_id if conversation else "{conversation_id}"
    return Form(
        form_name="Chat Settings",
        submit_path=f"/agents/{agent.agent_id}/{conversation_id}/chat-settings",
        form_inputs=[reasoning] if efforts else [],
    )


def choose_reasoning_effort(agent: Agent, caller: Owner, conversation: Conversation, effort: str | None) -> None:
    """Keep the chat's choice; None goes back to the agent's setting. Raises ValueError for an effort the caller
    isn't offered."""
    choice = None
    if effort:
        if effort not in _offered_efforts(agent, caller):
            raise ValueError(f"Reasoning effort '{effort}' isn't available for this chat")
        choice = ReasoningChoice(effort=effort, provider=agent.agent_provider, model=agent.agent_model)
    ConversationRepository().update_reasoning_choice(conversation, choice)


def _offered_efforts(agent: Agent, caller: Owner) -> list[str]:
    if agent.owner_id != caller.user_id:
        return []
    return model_reasoning_efforts(FormOptionsContext(owner=caller), agent.agent_provider, agent.agent_model)
