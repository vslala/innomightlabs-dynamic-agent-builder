"""The groups tools are switched on and off in.

A module of its own, with no imports, so anything can name a category without loading the tools.
"""

from enum import Enum


class ToolCategory(str, Enum):
    """Decides whether a tool's definition is offered to the model this turn, and whether it may run.

    An agent with no skills installed should not be told about skill tools. Which categories a turn offers is its
    architecture's tool families (`tool_runtime/families.py`).
    """

    NATIVE = "native"
    KNOWLEDGE = "knowledge"
    SKILL = "skill"
    MCP = "mcp"
    #: Ila's blueprint and form tools; only the Vishwakarma architecture offers them.
    BUILDER = "builder"
    #: `read_image`: offered only when the conversation holds an image and image input is available.
    IMAGE = "image"
    #: Reading uploaded documents: offered when the conversation references one or a knowledge base is linked.
    DOCUMENT = "document"
