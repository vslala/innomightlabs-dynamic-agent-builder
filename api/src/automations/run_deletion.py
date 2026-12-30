"""Deleting an automation run and everything it produced."""

from __future__ import annotations

from datetime import datetime, timezone

from src.accounts.owner import member_partition
from src.artifacts.models import Artifact
from src.artifacts.repository import ArtifactRepository
from src.artifacts.storage import ArtifactStorage
from src.automations.event_log import run_prefix
from src.automations.models import AutomationRun
from src.automations.repository import AutomationRepository
from src.conversations.deletion import delete_conversation
from src.conversations.models import AutomationConversation
from src.conversations.repository import ConversationRepository


class RunDeletion:
    """Safe to repeat: every step takes "already gone" as done, and the run's item goes last, so a run that failed
    partway is still there to delete again. What's left is a reference to it and the automation's count.

    Make one for each batch of runs: it reads a member's artifacts once, however many of their runs it deletes.
    """

    def __init__(
        self,
        automation_repo: AutomationRepository | None = None,
        artifact_repo: ArtifactRepository | None = None,
        artifact_storage: ArtifactStorage | None = None,
        conversation_repo: ConversationRepository | None = None,
    ):
        self.automation_repo = automation_repo or AutomationRepository()
        self.artifact_repo = artifact_repo or ArtifactRepository()
        self.artifact_storage = artifact_storage or ArtifactStorage()
        self.conversation_repo = conversation_repo or ConversationRepository()
        self._artifacts: dict[str, list[Artifact]] = {}

    def delete(self, account_id: str, run: AutomationRun) -> None:
        partition = member_partition(account_id, run.created_by)

        for artifact in self._artifacts_in(partition):
            if artifact.belongs_to_run(run.run_id, run.conversation_id):
                self.artifact_storage.delete_artifact(artifact.s3_key)
                self.artifact_repo.delete(artifact)

        self.artifact_storage.delete_prefix(run_prefix(account_id, run.created_by, run.run_id))

        if run.conversation_id:
            conversation = self.conversation_repo.find_by_id(run.conversation_id, partition)
            if isinstance(conversation, AutomationConversation):
                delete_conversation(conversation, partition, media_required=True)

        self.automation_repo.purge_run(run, datetime.now(timezone.utc))

    def _artifacts_in(self, partition: str) -> list[Artifact]:
        if partition not in self._artifacts:
            self._artifacts[partition] = list(self.artifact_repo.iter_in(partition))
        return self._artifacts[partition]
