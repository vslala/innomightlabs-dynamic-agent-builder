"""Automation run retention: the account's setting for how long runs are kept, and the sweep that applies it."""

from __future__ import annotations

import logging
from collections.abc import Callable, Iterator
from datetime import datetime, timedelta, timezone
from typing import Any

from boto3.dynamodb.conditions import Key
from pydantic import BaseModel, Field

from src.automations.models import TERMINAL_RUN_STATUSES, Automation, AutomationRun
from src.automations.repository import AutomationRepository
from src.automations.run_deletion import RunDeletion
from src.automations.run_state import AutomationRunStateService
from src.common import as_aware_utc
from src.config import settings
from src.db import get_dynamodb_resource
from src.form_models import (
    Form,
    FormInput,
    FormInputType,
    FormInputValidation,
    FormInputValidationFormat,
    SelectOption,
)

log = logging.getLogger(__name__)

MIN_RETENTION_DAYS = 1
MAX_RETENTION_DAYS = 3650
DEFAULT_RETENTION_DAYS = 30
#: Only accounts with retention on are in this gsi2 partition, so the sweep never scans the table
RETENTION_INDEX_PK = "AutomationRunRetention#enabled"


class RunRetentionRequest(BaseModel):
    enabled: bool
    retention_days: int = Field(default=DEFAULT_RETENTION_DAYS, ge=MIN_RETENTION_DAYS, le=MAX_RETENTION_DAYS)


class RunRetentionResponse(BaseModel):
    enabled: bool
    retention_days: int


class RunRetentionSettings(BaseModel):
    """When on, a run is deleted with everything it produced once it finished `retention_days` ago. Off unless an
    admin turns it on."""

    account_id: str
    enabled: bool = False
    retention_days: int = Field(default=DEFAULT_RETENTION_DAYS, ge=MIN_RETENTION_DAYS, le=MAX_RETENTION_DAYS)
    #: The user_id of whoever last changed it, for audit
    updated_by: str | None = None
    updated_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))

    @property
    def pk(self) -> str:
        return f"Account#{self.account_id}"

    @property
    def sk(self) -> str:
        return "AutomationRunRetention"

    def to_dynamo_item(self) -> dict[str, Any]:
        item = {**self.model_dump(mode="json"), "pk": self.pk, "sk": self.sk, "entity_type": "AutomationRunRetention"}
        if self.enabled:
            item["gsi2_pk"] = RETENTION_INDEX_PK
            item["gsi2_sk"] = self.pk
        return item

    @classmethod
    def from_dynamo_item(cls, item: dict[str, Any]) -> RunRetentionSettings:
        return cls.model_validate(item)

    def to_response(self) -> RunRetentionResponse:
        return RunRetentionResponse(enabled=self.enabled, retention_days=self.retention_days)


class RunRetentionRepository:
    def __init__(self):
        self.table = get_dynamodb_resource().Table(settings.dynamodb_table)

    def find_in_account(self, account_id: str) -> RunRetentionSettings:
        """The account's setting; off when it has never saved one."""
        default = RunRetentionSettings(account_id=account_id)
        item = self.table.get_item(Key={"pk": default.pk, "sk": default.sk}).get("Item")
        return RunRetentionSettings.from_dynamo_item(item) if item else default

    def save(self, retention: RunRetentionSettings) -> RunRetentionSettings:
        # Replaces the whole item, so turning retention off also takes the account out of the index
        self.table.put_item(Item=retention.to_dynamo_item())
        return retention

    def list_enabled(self) -> list[RunRetentionSettings]:
        query: dict[str, Any] = {
            "IndexName": "gsi2",
            "KeyConditionExpression": Key("gsi2_pk").eq(RETENTION_INDEX_PK),
        }
        found: list[RunRetentionSettings] = []
        while True:
            response = self.table.query(**query)
            found.extend(RunRetentionSettings.from_dynamo_item(item) for item in response.get("Items", []))
            if "LastEvaluatedKey" not in response:
                return found
            query["ExclusiveStartKey"] = response["LastEvaluatedKey"]


def build_run_retention_form(current: RunRetentionSettings) -> Form:
    return Form(
        form_name="Automation Run Retention",
        submit_path="/automations/settings/run-retention",
        form_inputs=[
            FormInput(
                input_type=FormInputType.SELECT,
                name="enabled",
                label="Purge old automation runs",
                value="true" if current.enabled else "false",
                options=[
                    SelectOption(value="true", label="Enabled"),
                    SelectOption(value="false", label="Disabled"),
                ],
            ),
            FormInput(
                input_type=FormInputType.TEXT,
                name="retention_days",
                label="Days to keep a run",
                value=str(current.retention_days),
                validation=FormInputValidation(
                    format=FormInputValidationFormat.NUMBER,
                    minimum=MIN_RETENTION_DAYS,
                    maximum=MAX_RETENTION_DAYS,
                ),
            ),
        ],
    )


class RunRetentionSweep:
    """Deletes the runs that have outlived their account's retention, including those of deleted automations. What
    one sweep leaves or fails to delete, a later one finds again."""

    def __init__(
        self,
        retention_repo: RunRetentionRepository | None = None,
        automation_repo: AutomationRepository | None = None,
        deletion: RunDeletion | None = None,
        clock: Callable[[], datetime] = lambda: datetime.now(timezone.utc),
    ):
        self.retention_repo = retention_repo or RunRetentionRepository()
        self.automation_repo = automation_repo or AutomationRepository()
        self.deletion = deletion or RunDeletion(automation_repo=self.automation_repo)
        self.run_state = AutomationRunStateService(self.automation_repo)
        self.clock = clock

    def sweep(self) -> int:
        """How many runs were deleted: at most the configured number, so a large backlog goes over several sweeps."""
        budget = settings.automation_run_retention_max_deletions_per_sweep
        deleted = 0
        for retention in self.retention_repo.list_enabled():
            for automation in self.automation_repo.list_in_account(retention.account_id, include_deleted=True):
                for run in self._expired_runs(automation, retention.retention_days):
                    if deleted >= budget:
                        return deleted
                    try:
                        self.deletion.delete(retention.account_id, run)
                        deleted += 1
                    except Exception:
                        log.warning("Couldn't delete automation run %s", run.run_id, exc_info=True)
        return deleted

    def _expired_runs(self, automation: Automation, retention_days: int) -> Iterator[AutomationRun]:
        """Runs that ended more than `retention_days` ago. One whose worker died never gets an end time, so its
        last heartbeat stands in."""
        now = self.clock()
        cutoff = now - timedelta(days=retention_days)
        for run in self.automation_repo.iter_runs_created_before(automation.automation_id, cutoff):
            if run.status not in TERMINAL_RUN_STATUSES and not self.run_state.is_stale(run, now):
                continue
            if as_aware_utc(run.completed_at or run.last_heartbeat_at or run.created_at) <= cutoff:
                yield run
