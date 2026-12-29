"""The feature flags of each Krishna agent. One architecture (`architectures/krishna.py`) runs them all."""

from dataclasses import dataclass

from src.agents.tool_categories import ToolCategory


@dataclass(frozen=True)
class KrishnaProfile:
    name: str
    #: How much conversation history the model is shown
    max_context_words: int
    #: The tool categories switched on. Anything else is neither loaded for a turn nor offered to the model, and a
    #: tool that isn't offered cannot run.
    tools: frozenset[ToolCategory] = frozenset()

    @property
    def has_memory(self) -> bool:
        """Core memory in the system prompt, and the tools that keep it."""
        return ToolCategory.NATIVE in self.tools


#: Plain conversation. Its only tools read the files attached to the chat, so whoever talks to it can reach nothing
#: but what was attached there (the League report agent, which attaches nothing, relies on that).
KRISHNA_MINI = KrishnaProfile("krishna-mini", max_context_words=10_000, tools=frozenset({ToolCategory.DOCUMENT}))

KRISHNA_MEMGPT = KrishnaProfile(
    "krishna-memgpt",
    max_context_words=8_000,
    tools=frozenset(
        {
            ToolCategory.NATIVE,
            ToolCategory.KNOWLEDGE,
            ToolCategory.SKILL,
            ToolCategory.MCP,
            ToolCategory.IMAGE,
            ToolCategory.DOCUMENT,
        }
    ),
)

KRISHNA_PROFILES = {profile.name: profile for profile in (KRISHNA_MINI, KRISHNA_MEMGPT)}
