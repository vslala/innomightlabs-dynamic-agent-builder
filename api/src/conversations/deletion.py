"""Deleting a conversation with everything under it, for the chat route and automation run retention."""

import logging

from src.agents.image_generation.storage import ConversationMediaStorage
from src.conversations.documents import document_owner
from src.conversations.models import Conversation
from src.conversations.reports import ContentReportRepository
from src.conversations.repository import ConversationRepository
from src.documents.service import get_document_service
from src.messages.repositories import get_message_repository

log = logging.getLogger(__name__)


class ConversationFilesError(Exception):
    """The conversation's documents couldn't be deleted. Nothing else was touched."""


class ConversationDeletionError(Exception):
    """The conversation's record couldn't be deleted."""


def delete_conversation(conversation: Conversation, partition: str, *, media_required: bool = False) -> None:
    """A document must not outlive its conversation, so documents go first and a failure leaves everything else to
    delete again.

    Media is named by the messages, so it goes before them. With `media_required`, a media failure raises and leaves
    the messages for a retry to read; otherwise it is logged, because a person who pressed Delete can't retry it.
    """
    conversation_id = conversation.conversation_id
    try:
        get_document_service().delete_all(document_owner(conversation))
    except Exception as exc:
        raise ConversationFilesError(conversation_id) from exc

    messages = get_message_repository("dynamodb")
    try:
        media = ConversationMediaStorage()
        # By key, because each agent that answered here stored its images under its own prefix
        for message in messages.find_by_conversation(conversation_id):
            for image in [*message.images, *message.image_attachments]:
                media.delete_object(image.s3_key)
        media.delete_conversation_prefix(conversation.agent_id, conversation_id)
    except Exception:
        if media_required:
            raise
        log.warning("Failed to delete media for conversation %s", conversation_id, exc_info=True)

    messages.delete_by_conversation(conversation_id)
    ContentReportRepository().delete_for_conversation(conversation_id)
    if not ConversationRepository().delete_by_id(conversation_id, partition):
        raise ConversationDeletionError(conversation_id)
