"""
Agent Architecture factory.

Returns the appropriate architecture based on the agent's configuration.
"""

from collections.abc import Callable
from functools import partial

from src.agents.krishna_profiles import KRISHNA_PROFILES
from src.messages.repositories import MessageRepository

from .base import AgentArchitecture
from .krishna import KrishnaArchitecture

ArchitectureFactory = Callable[..., AgentArchitecture]


def get_agent_architecture(
    architecture_name: str,
    *,
    message_repository: MessageRepository | None = None,
) -> AgentArchitecture:
    """
    Get an agent architecture instance by name.

    Args:
        architecture_name: The name of the architecture (e.g., "krishna-mini")
        message_repository: Optional message repository override for this runtime

    Returns:
        An instance of the appropriate architecture

    Raises:
        ValueError: If the architecture name is not supported
    """
    # A runtime that works differently (not just with other tools) gets its own class and an entry here
    factories: dict[str, ArchitectureFactory] = {
        name: partial(KrishnaArchitecture, profile) for name, profile in KRISHNA_PROFILES.items()
    }

    factory = factories.get(architecture_name)
    if not factory:
        supported = ", ".join(factories.keys())
        raise ValueError(
            f"Unknown architecture: '{architecture_name}'. Supported: {supported}"
        )

    return factory(message_repository=message_repository)
