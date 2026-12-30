"""Automation run retention: the account's setting, which runs it deletes, and that nothing of theirs is left."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import boto3
import pytest

from src.accounts.owner import Owner
from src.artifacts.models import ArtifactSource
from src.artifacts.service import ArtifactService
from src.automations.event_log import StepEventLogStore
from src.automations.models import (
    AutomationRun,
    AutomationRunNodeResult,
    AutomationRunStatus,
    CreateAutomationRequest,
)
from src.automations.repository import AutomationRepository
from src.automations.retention import RunRetentionRepository, RunRetentionSettings, RunRetentionSweep
from src.automations.run_deletion import RunDeletion
from src.automations.service import AutomationService
from src.config import settings
from src.conversations.models import AutomationConversation
from src.conversations.repository import ConversationRepository
from src.messages.models import Message, MessageImage
from src.messages.repositories import get_message_repository
from tests.mock_data import AUTOMATION_CREATE_REQUEST, TEST_USER_EMAIL, TEST_USER_EMAIL_2, owner_for, user_id_for
from tests.oauth_handoff import owner_headers

SETTING_URL = "/automations/settings/run-retention"


@pytest.fixture
def owner() -> Owner:
    return owner_for(TEST_USER_EMAIL)


@pytest.fixture
def media(dynamodb_table):
    s3 = boto3.client("s3", region_name=settings.conversation_media_region)
    s3.create_bucket(Bucket=settings.conversation_media_bucket)
    return s3


def stored_keys(s3) -> set[str]:
    listed = s3.list_objects_v2(Bucket=settings.conversation_media_bucket).get("Contents", [])
    return {item["Key"] for item in listed}


def keep_for(owner: Owner, days: int = 7, enabled: bool = True) -> None:
    RunRetentionRepository().save(
        RunRetentionSettings(account_id=owner.account_id, enabled=enabled, retention_days=days)
    )


def make_automation(owner: Owner):
    request = CreateAutomationRequest(**AUTOMATION_CREATE_REQUEST)
    return AutomationService(repo=AutomationRepository()).create_automation(request, owner).automation


def make_run(
    owner: Owner,
    automation_id: str,
    *,
    age_days: float,
    status: AutomationRunStatus = AutomationRunStatus.SUCCEEDED,
    ended_days_ago: float | None = None,
    conversation_id: str | None = None,
) -> AutomationRun:
    now = datetime.now(timezone.utc)
    started = now - timedelta(days=age_days)
    ended = now - timedelta(days=age_days if ended_days_ago is None else ended_days_ago)
    finished = status not in {AutomationRunStatus.PENDING, AutomationRunStatus.RUNNING}
    return AutomationRepository().save_run(
        AutomationRun(
            automation_id=automation_id,
            conversation_id=conversation_id,
            status=status,
            context={"input": {"note": "kept"}},
            created_by=owner.user_id,
            created_at=started,
            completed_at=ended if finished else None,
            last_heartbeat_at=ended,
        )
    )


def exists(run: AutomationRun) -> bool:
    return AutomationRepository().find_run_by_id(run.run_id) is not None


# Setting


def test_retention_is_off_until_an_admin_turns_it_on(test_client, auth_headers, owner) -> None:
    assert test_client.get(SETTING_URL, headers=auth_headers).json() == {"enabled": False, "retention_days": 30}
    assert RunRetentionRepository().list_enabled() == []

    form = test_client.get(f"{SETTING_URL}/form", headers=auth_headers).json()
    assert [(field["name"], field["value"]) for field in form["form_inputs"]] == [
        ("enabled", "false"),
        ("retention_days", "30"),
    ]


def test_turning_it_off_takes_the_account_out_of_the_sweep(test_client, auth_headers, owner) -> None:
    saved = test_client.put(SETTING_URL, json={"enabled": "true", "retention_days": "14"}, headers=auth_headers)

    assert saved.json() == {"enabled": True, "retention_days": 14}
    assert [item.account_id for item in RunRetentionRepository().list_enabled()] == [owner.account_id]

    test_client.put(SETTING_URL, json={"enabled": False, "retention_days": 14}, headers=auth_headers)

    assert RunRetentionRepository().list_enabled() == []
    assert RunRetentionRepository().find_in_account(owner.account_id).updated_by == owner.user_id


@pytest.mark.parametrize("days", [0, 3651, "soon"])
def test_days_out_of_range_are_refused(test_client, auth_headers, days) -> None:
    refused = test_client.put(SETTING_URL, json={"enabled": True, "retention_days": days}, headers=auth_headers)

    assert refused.status_code == 422


def test_a_plain_member_can_read_the_setting_but_not_change_it(test_client, team_account) -> None:
    member = {**owner_headers(TEST_USER_EMAIL_2), "X-Account-Id": team_account}

    refused = test_client.put(SETTING_URL, json={"enabled": True, "retention_days": 1}, headers=member)

    assert refused.status_code == 403
    assert test_client.get(SETTING_URL, headers=member).json()["enabled"] is False
    assert RunRetentionRepository().find_in_account(team_account).updated_by != user_id_for(TEST_USER_EMAIL_2)


# Which runs go


def test_only_runs_that_ended_before_the_cutoff_are_deleted(media, owner) -> None:
    automation = make_automation(owner)
    keep_for(owner, days=7)
    old = [
        make_run(owner, automation.automation_id, age_days=30, status=status)
        for status in (AutomationRunStatus.SUCCEEDED, AutomationRunStatus.FAILED, AutomationRunStatus.CANCELLED)
    ]
    recent = make_run(owner, automation.automation_id, age_days=6)
    finished_recently = make_run(owner, automation.automation_id, age_days=30, ended_days_ago=1)

    assert RunRetentionSweep().sweep() == 3

    assert not any(exists(run) for run in old)
    assert exists(recent) and exists(finished_recently)


def test_a_live_run_stays_and_one_whose_worker_died_goes(media, owner) -> None:
    automation = make_automation(owner)
    keep_for(owner, days=7)
    live = make_run(
        owner, automation.automation_id, age_days=30, ended_days_ago=0, status=AutomationRunStatus.RUNNING
    )
    abandoned = make_run(owner, automation.automation_id, age_days=30, status=AutomationRunStatus.RUNNING)

    RunRetentionSweep().sweep()

    assert exists(live) and not exists(abandoned)


def test_nothing_is_deleted_while_retention_is_off(media, owner) -> None:
    automation = make_automation(owner)
    keep_for(owner, days=7, enabled=False)
    run = make_run(owner, automation.automation_id, age_days=400)

    assert RunRetentionSweep().sweep() == 0
    assert exists(run)


def test_a_deleted_automations_runs_are_purged_too(media, owner) -> None:
    automation = make_automation(owner)
    run = make_run(owner, automation.automation_id, age_days=30)
    AutomationService(repo=AutomationRepository()).delete_automation(automation.automation_id, owner)
    keep_for(owner)

    assert RunRetentionSweep().sweep() == 1
    assert not exists(run)


def test_a_large_backlog_goes_over_several_sweeps(media, owner, monkeypatch) -> None:
    monkeypatch.setattr(settings, "automation_run_retention_max_deletions_per_sweep", 2)
    automation = make_automation(owner)
    keep_for(owner)
    for _ in range(3):
        make_run(owner, automation.automation_id, age_days=30)

    assert [RunRetentionSweep().sweep() for _ in range(3)] == [2, 1, 0]


# What goes with a run


def save_artifact(owner: Owner, **source: str):
    service = ArtifactService()
    created = service.create_artifact(
        account_id=owner.account_id,
        user_id=owner.user_id,
        artifact_type="text",
        title="Report",
        filename="report.txt",
        mime_type="text/plain",
        body=b"numbers",
        source=ArtifactSource(**source),
    )
    found = service.repository.find_by_id(owner.member_pk, created.artifact_id)
    assert found is not None
    return found


def artifact_ids(owner: Owner) -> set[str]:
    return {item.artifact_id for item in ArtifactService().repository.iter_in(owner.member_pk)}


class FinishedRun:
    """An old run with one of everything a run can leave behind."""

    def __init__(self, owner: Owner, s3):
        self.owner = owner
        self.automation = make_automation(owner)
        self.conversation = ConversationRepository().save(
            AutomationConversation(
                title="Run",
                agent_id="first-agent",
                account_id=owner.account_id,
                created_by=owner.user_id,
                automation_id=self.automation.automation_id,
                automation_run_id="set-below",
            )
        )
        cid = self.conversation.conversation_id
        self.run = make_run(owner, self.automation.automation_id, age_days=30, conversation_id=cid)
        AutomationRepository().save_node_result(
            AutomationRunNodeResult(
                run_id=self.run.run_id, automation_id=self.automation.automation_id, node_id="step",
                node_type="start", status="succeeded", started_at=self.run.created_at,
            )
        )
        StepEventLogStore().save(owner, self.run.run_id, "result", [{"event_type": "x"}])
        # An image another agent of the run made is stored under that agent, not the conversation's
        image_key = f"agents/second-agent/conversations/{cid}/images/chart.png"
        s3.put_object(Bucket=settings.conversation_media_bucket, Key=image_key, Body=b"png")
        get_message_repository("dynamodb").save(
            Message(
                conversation_id=cid,
                role="assistant",
                content="Done",
                images=[MessageImage(s3_key=image_key, filename="chart.png", mime_type="image/png", size_bytes=3)],
            )
        )
        self.artifacts = [
            save_artifact(owner, automation_run_id=self.run.run_id),
            save_artifact(owner, conversation_id=cid),
        ]

    def assert_gone(self, s3) -> None:
        repo = AutomationRepository()
        assert not exists(self.run)
        assert repo.find_runs_by_automation(self.automation.automation_id)[0] == []
        assert repo.find_node_results(self.run.run_id) == []
        cid = self.conversation.conversation_id
        assert ConversationRepository().find_by_id(cid, self.owner.member_pk) is None
        assert get_message_repository("dynamodb").find_by_conversation(cid) == []
        assert not artifact_ids(self.owner) & {item.artifact_id for item in self.artifacts}
        assert not any(cid in key or self.run.run_id in key for key in stored_keys(s3))


def test_a_purged_run_leaves_nothing_behind(media, owner) -> None:
    finished = FinishedRun(owner, media)
    unrelated = [save_artifact(owner, conversation_id="a-chat"), save_artifact(owner)]
    keep_for(owner)

    assert RunRetentionSweep().sweep() == 1

    finished.assert_gone(media)
    assert artifact_ids(owner) == {item.artifact_id for item in unrelated}
    assert {item.s3_key for item in unrelated} == stored_keys(media)


def test_a_run_that_fails_to_delete_is_finished_by_a_later_sweep(media, owner, monkeypatch) -> None:
    finished = FinishedRun(owner, media)
    keep_for(owner)
    deletion = RunDeletion()

    def unavailable(prefix: str) -> int:
        raise OSError("S3 is unavailable")

    monkeypatch.setattr(deletion.artifact_storage, "delete_prefix", unavailable)

    assert RunRetentionSweep(deletion=deletion).sweep() == 0
    assert exists(finished.run)

    assert RunRetentionSweep().sweep() == 1
    finished.assert_gone(media)


def test_a_run_without_a_conversation_takes_no_other_runs_artifacts(media, owner) -> None:
    automation = make_automation(owner)
    run = make_run(owner, automation.automation_id, age_days=30)
    unrelated = save_artifact(owner)
    keep_for(owner)

    assert RunRetentionSweep().sweep() == 1

    assert not exists(run)
    assert artifact_ids(owner) == {unrelated.artifact_id}


# What stays behind


def purged_counts(test_client, auth_headers, automation_id: str, days: int = 30) -> dict:
    url = f"/automations/{automation_id}/purged-runs?days={days}"
    return test_client.get(url, headers=auth_headers).json()


def test_each_purged_run_leaves_a_reference_and_is_counted(media, test_client, auth_headers, owner) -> None:
    automation = make_automation(owner)
    other = make_automation(owner)
    keep_for(owner)
    runs = [make_run(owner, automation.automation_id, age_days=30) for _ in range(2)]
    make_run(owner, other.automation_id, age_days=30)

    RunRetentionSweep().sweep()

    assert purged_counts(test_client, auth_headers, automation.automation_id) == {
        "days": 30, "removed": 2, "removed_total": 2,
    }
    assert purged_counts(test_client, auth_headers, other.automation_id)["removed_total"] == 1
    references = AutomationRepository()._items(automation.automation_id, "PurgedRun#")
    assert {item["run_id"] for item in references} == {run.run_id for run in runs}
    assert all(item["status"] == "succeeded" and "context" not in item for item in references)


def test_the_period_count_leaves_out_older_removals(media, test_client, auth_headers, owner) -> None:
    automation = make_automation(owner)
    repo = AutomationRepository()
    now = datetime.now(timezone.utc)
    for days_ago in (1, 45):
        run = make_run(owner, automation.automation_id, age_days=100)
        repo.purge_run(run, now - timedelta(days=days_ago))

    assert purged_counts(test_client, auth_headers, automation.automation_id)["removed"] == 1
    assert purged_counts(test_client, auth_headers, automation.automation_id, days=60) == {
        "days": 60, "removed": 2, "removed_total": 2,
    }


def test_a_run_purged_twice_is_counted_once(media, owner) -> None:
    automation = make_automation(owner)
    repo = AutomationRepository()
    run = make_run(owner, automation.automation_id, age_days=30)

    repo.purge_run(run, datetime.now(timezone.utc))
    repo.purge_run(run, datetime.now(timezone.utc))

    assert repo.total_purged_runs(automation.automation_id) == 1
    assert repo.count_purged_runs(automation.automation_id, run.created_at) == 1


def test_an_outsider_cannot_count_another_accounts_removals(test_client, owner) -> None:
    automation = make_automation(owner)

    refused = test_client.get(
        f"/automations/{automation.automation_id}/purged-runs", headers=owner_headers(TEST_USER_EMAIL_2)
    )

    assert refused.status_code == 404


@pytest.mark.parametrize("days", [0, 366])
def test_a_period_outside_what_is_kept_is_refused(test_client, auth_headers, owner, days) -> None:
    automation = make_automation(owner)

    refused = test_client.get(
        f"/automations/{automation.automation_id}/purged-runs?days={days}", headers=auth_headers
    )

    assert refused.status_code == 422
