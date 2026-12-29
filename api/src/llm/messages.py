"""What the model is given: the conversation as typed messages, in no vendor's shape.

The turn builds its context from these, and each provider renders them its own way.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Annotated, Any, Literal

from pydantic import BaseModel, Field


MessageRole = Literal["system", "user", "assistant"]


class TextBlock(BaseModel):
    type: Literal["text"] = "text"
    text: str


class ToolUseBlock(BaseModel):
    type: Literal["tool_use"] = "tool_use"
    id: str
    name: str
    input: dict[str, Any] = Field(default_factory=dict)
    thought_signature: bytes | None = None


class ToolResultBlock(BaseModel):
    type: Literal["tool_result"] = "tool_result"
    tool_use_id: str
    content: str


class ImageBlock(BaseModel):
    """An image the model should look at. Only user messages carry one; each provider renders it its own way."""

    type: Literal["image"] = "image"
    media_type: str
    data: bytes

    @property
    def format(self) -> str:
        """`png`, `jpeg`, `gif` or `webp`: the name Bedrock gives the format."""
        return self.media_type.removeprefix("image/")


class ReasoningBlock(BaseModel):
    """What a model thought before it spoke or called a tool, in its vendor's own shape. It goes back unchanged, so the
    model carries on from it instead of working it out again; no other model can read it."""

    type: Literal["reasoning"] = "reasoning"
    #: The vendor and model that made it: `reasoning_maker`.
    maker: str
    data: dict[str, Any]
    #: The vendor refuses it once the system prompt, the tools or an earlier message is not what the model saw.
    bound: bool = False


ContentBlock = TextBlock | ToolUseBlock | ToolResultBlock | ImageBlock | ReasoningBlock


class ChatMessage(BaseModel):
    role: MessageRole
    content: list[Annotated[ContentBlock, Field(discriminator="type")]]

    @classmethod
    def of(cls, role: MessageRole, text: str) -> ChatMessage:
        """A message that only says something."""
        return cls(role=role, content=[TextBlock(text=text)])

    @property
    def text(self) -> str:
        """What the message says: its text blocks, without tool calls, results or images."""
        return "\n".join(block.text for block in self.content if isinstance(block, TextBlock))


@dataclass(frozen=True)
class MessageSplit:
    system_prompt: str | None
    conversation: list[ChatMessage]


def split_system_messages(messages: list[ChatMessage]) -> MessageSplit:
    """The system prompt on its own, as most vendors take it."""
    system_chunks = [text for message in messages if message.role == "system" and (text := message.text.strip())]
    return MessageSplit(
        system_prompt="\n\n".join(system_chunks) or None,
        conversation=[message for message in messages if message.role != "system"],
    )


def reasoning_maker(vendor: str, model: str) -> str:
    return f"{vendor}/{model}"


def readable_by(messages: list[ChatMessage], maker: str) -> list[ChatMessage]:
    """The conversation without the reasoning of other models, which `maker` can't read."""
    return [
        message.model_copy(
            update={
                "content": [
                    block
                    for block in message.content
                    if not isinstance(block, ReasoningBlock) or block.maker == maker
                ]
            }
        )
        for message in messages
    ]
