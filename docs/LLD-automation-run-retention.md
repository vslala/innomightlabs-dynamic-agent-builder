# Automation run retention

| Field | Value |
| --- | --- |
| Status | ✅ Implemented (not yet deployed) |
| Owner | vslala |
| Last reviewed | 2026-12-30 |
| Scope | `api/src/automations/`, `api/src/conversations/`, `api/src/artifacts/`, `api/src/common/s3.py`, `api/src/scheduler/runtime.py`, `api/src/config/settings.py`, `spa/src/pages/dashboard/`, `spa/src/services/automations/` |
| Depends on | [Automations module](../api/docs/LLD-automations-module.md), [Scheduler architecture](../api/docs/LLD-scheduler-architecture.md), [Automation run inspector](LLD-automation-run-inspector.md), [Documents](LLD-documents.md) |

> **Summary:** Every automation run used to be kept forever, with its conversation, messages, generated images, step
> event logs and saved artifacts. The account now has a purge policy on the Settings page, **Automation Run
> Retention**: off by default; when an admin turns it on and chooses a number of days, a run is deleted with all of
> that once it finished longer ago than that. Automation definitions are never deleted. A reaper applies it, deleting
> in reverse order with the run item as the commit point, so a sweep that fails partway is finished by a later one.

## Implementation notes

- **Age, not count.** The first draft kept the newest N runs of each automation. The requirement is a number of days
  to retain runs, so the setting is `retention_days` (1 to 3650, default 30).
- **A trace of each removed run** (added 2026-12-30): see [What stays behind](#what-stays-behind). Runs purged
  before this shipped were not recorded and can't be counted.
- **Deleted automations are included.** Their runs expire the same way; otherwise they would be kept forever.
- **No grace period.** The shortest retention is one day, which already covers a person reading a run that just ended.
- **Abandoned runs.** Nothing marks a dead run failed unless someone views it, so the sweep also takes a pending or
  running run whose heartbeat has expired, dated by that heartbeat.
- **The form's number field** is a `text` input with `validation.format = number`; there is no `number` input type.
- **Not yet checked in production:** the AWS identity the API runs as must be allowed `s3:ListBucket` for the
  `accounts/*` prefix of the media bucket (event logs are deleted by prefix). Without it, expired runs stay and the
  sweep logs a warning for each.

## Context and problem

A run leaves data in six places. None of it expires, and nothing deletes a run: deleting an automation only
soft-deletes the automation item (`AutomationService.delete_automation`, `api/src/automations/service.py:164`).

| What | Where | Written by |
| --- | --- | --- |
| Run item | `pk=Automation#{automation_id}`, `sk=Run#{created_at}#{run_id}` (holds the whole `context`) | `AutomationRepository.save_run` |
| Run lookup copy | `pk=AutomationRun#{run_id}`, `sk=Run` | `AutomationRepository.save_run` |
| Step results | `pk=AutomationRun#{run_id}`, `sk=NodeResult#{started_at}#{node_id}` | `AutomationRepository.save_node_result` |
| Step event logs (S3) | `accounts/{aid}/members/{uid}/automation-runs/{run_id}/{result_id}.json` | `StepEventLogStore.save` (`automations/event_log.py`) |
| Run conversation | `AutomationConversation` in the owner's member partition (`sk=CONVERSATION#{cid}`), with messages, audit rows, image rows, consent requests and turns under `CONVERSATION#{cid}`, documents in the documents ledger, generated images and uploads under `agents/{agent_id}/conversations/{cid}/` in the media bucket | `AutomationRunner.create_run` (`automations/runner.py:210`), the agent loop, `ConversationMediaStorage` |
| Artifacts | `Artifact` rows in the owner's member partition (`sk=Artifact#{created_at}#{artifact_id}`) and files under `accounts/{aid}/members/{uid}/artifacts/...` | `ArtifactService.create_artifact`, called by `upload_file`, `html_canvas`, `league_insights_report` and the builder canvas |

Two things make the cleanup harder than deleting a partition:

1. **Artifacts don't name their run reliably.** `upload_file` and `league_insights_report` set
   `source.automation_run_id`, but `html_canvas` sets only `source.conversation_id`
   (`skills/html_canvas/actions.py:41`). Every run has a conversation and both kinds of step run in it
   (`runner.py:495`), so the run's **conversation id** is the key that finds all of a run's artifacts.
   Artifacts are stored by member and found by id (gsi2), with no index by conversation.
2. **Deleting a conversation is router code.** The cascade (documents, messages, reports, media prefix, record)
   lives inline in `delete_conversation` (`conversations/router.py:459`), so a reaper can't reuse it. That cascade
   also deletes media only under `agents/{conversation.agent_id}/conversations/{cid}/`. An automation conversation's
   `agent_id` is just the first agent in the graph (`runner.py:212`). Images that a second agent generates in the
   same run go under that agent's prefix (`ConversationMediaStorage.build_image_key`), so deleting the conversation
   leaves them in S3 today.

The infra CLI runner's workspaces (Python, file system, Browser Studio) aren't part of this: the runner already
deletes a workspace an hour after its last use (`DEFAULT_WORKSPACE_TTL_SECONDS`,
`infra-cli-runner/src/infra_cli_runner/filesystem.py:34`). A file a run wants to keep becomes an artifact through
`upload_file`, and that artifact is covered here.

## Goals and non-goals

Goals

- An account setting, off by default: **keep a run for N days after it finishes**. Admins change it on the Settings
  page, and every member can see it.
- When it is on, a background sweep deletes expired runs with their step results, event logs, conversation (messages,
  images, uploads, documents, reports) and artifacts.
- Never delete a run that is still going.
- If a sweep is interrupted (a deploy, an S3 error), a later one finishes the job. A run is never left half-deleted
  but invisible.
- One conversation-deletion cascade, shared by the route and the reaper. It also fixes the multi-agent image leak
  described above.

Non-goals

- Deleting automation definitions.
- A different number of days for each automation. See "Alternatives".
- Token usage and billing records. They are the account's usage history, not run data, and they stay.
- Social post records (`connectors/social/posts.py`). They record what was published on a network, expire after 180
  days, and must outlive the run so the post history stays accurate.

## Design

```mermaid
flowchart TD
    subgraph SPA["Settings page"]
        card["AutomationRunRetentionCard (SchemaForm)"]:::new
    end
    subgraph API["API (Railway)"]
        routes["GET/PUT /automations/settings/run-retention"]:::new
        repo["RunRetentionRepository"]:::new
        reaper["SchedulerRuntime reaper<br/>internal:automation-run-retention"]:::new
        sweep["RunRetentionSweep"]:::new
        deletion["RunDeletion"]:::new
        convdel["delete_conversation()<br/>(moved out of the router)"]:::changed
        autorepo["AutomationRepository"]:::existing
        artrepo["ArtifactRepository"]:::existing
    end
    subgraph AWS
        ddb[("DynamoDB table")]:::existing
        s3[("Media bucket")]:::existing
    end

    card -- "enabled, retention_days" --> routes
    routes -- "save / read" --> repo
    repo -- "Account#{aid} / AutomationRunRetention<br/>+ sparse gsi2 when enabled" --> ddb
    reaper -- "every hour" --> sweep
    sweep -- "accounts with retention on (gsi2)" --> repo
    sweep -- "automations, old runs without context" --> autorepo
    sweep -- "expired runs" --> deletion
    deletion -- "artifacts of the run's conversation" --> artrepo
    deletion -- "conversation cascade" --> convdel
    deletion -- "event logs prefix, artifact files, media" --> s3
    deletion -- "node results, lookup, run item (last)" --> ddb

    classDef new fill:#e6f4ea,stroke:#1e7e34,color:#0b3d17
    classDef changed fill:#fff4e5,stroke:#b26a00,color:#4a2c00
    classDef existing fill:#eef2f7,stroke:#5b6b7f,color:#1f2a37
```

Green is new and orange is moved or changed. The reaper reads only run keys and a few fields, never the run's
`context`.

### 1. The setting

One item per account, following `VisionSettings`: any member reads it, and only admins write it (`settings_manager`,
`settings/access.py`).

```python
# api/src/automations/retention.py
class RunRetentionSettings(BaseModel):
    account_id: str
    enabled: bool = False
    retention_days: int = Field(default=30, ge=1, le=3650)
    updated_by: str | None = None
    updated_at: datetime

    def to_dynamo_item(self) -> dict[str, Any]:
        item = {..., "pk": f"Account#{self.account_id}", "sk": "AutomationRunRetention"}
        if self.enabled:
            item["gsi2_pk"] = "AutomationRunRetention#enabled"
            item["gsi2_sk"] = self.pk
        return item
```

`put_item` replaces the whole item, so turning retention off takes the account out of the sparse index, and the reaper
never scans the table.

### 2. Routes and form

| Route | Who | Returns |
| --- | --- | --- |
| `GET /automations/settings/run-retention` | any member | `{enabled, retention_days}`; off and 30 when never saved |
| `GET /automations/settings/run-retention/form` | any member | the form: Enabled/Disabled and the number of days |
| `PUT /automations/settings/run-retention` | `settings_manager` | the saved setting; 422 when the days are out of range |

They are declared before `/{automation_id}` on the automations router.

### 3. Which runs go

For each account in the index and each of its automations, deleted ones included:

```mermaid
flowchart TD
    q["Query Automation#{id}, sk between Run# and Run#{cutoff}<br/>oldest first, without context"] --> each{"For each run created before the cutoff"}
    each -- "pending / running with a live heartbeat" --> leave["Leave it"]
    each -- "ended after the cutoff" --> leave2["Leave it"]
    each -- "ended before the cutoff" --> del["RunDeletion.delete(run)"]
    del --> budget{"Sweep budget left?"}
    budget -- yes --> each
    budget -- no --> stop["Stop; the next sweep continues"]
```

`cutoff` is now minus `retention_days`. A run ends at `completed_at`; an abandoned one at its last heartbeat.

- A run is created before it ends, so the sort-key range finds every candidate without reading newer runs.
- The query projects only what the decision and the deletion need: a run's `context` can approach 400 KB.
- One sweep deletes at most 500 runs, so a large backlog after turning retention on goes over several sweeps. A run
  that fails to delete is logged and skipped.
- `TERMINAL_RUN_STATUSES` is shared with `AutomationRunner.execute_run`, so both agree on what "finished" means.

### 4. Deleting one run

```mermaid
sequenceDiagram
    participant S as RunRetentionSweep
    participant D as RunDeletion
    participant A as ArtifactRepository / Storage
    participant C as delete_conversation()
    participant E as Media bucket
    participant T as DynamoDB

    S->>D: delete(account_id, run keys)
    D->>A: artifacts of run (by conversation_id or automation_run_id)
    loop each artifact
        D->>E: delete artifact file (exact key)
        D->>T: delete Artifact row
    end
    D->>E: delete prefix accounts/{aid}/members/{uid}/automation-runs/{run_id}/
    D->>C: delete the run's AutomationConversation
    C->>T: documents, messages, image rows, reports
    C->>E: message image keys, upload keys, conversation prefixes
    C->>T: conversation row
    D->>T: NodeResult rows (AutomationRun#{run_id})
    D->>T: lookup item (AutomationRun#{run_id} / Run)
    D->>T: one transaction: delete the run item, put its reference, add 1 to the count (the commit point)
```

Each step tolerates the thing already being gone, so running it again after a crash is safe.

The order is the same as the documents module's reverse-order deletion (`documents/service.py:439`): delete what
only this run can reach first, then the records that lead to it, and the run item last. If anything fails, the run
item is still there: it still shows in the Runs tab and the next sweep finds it again. Deleting the run item first
would orphan the S3 objects and artifacts forever, since nothing else points at them.

```python
# api/src/automations/run_deletion.py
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
    self.automation_repo.purge_run(run, now)  # node results and lookup copy, then the run item
```

`RunDeletion.delete` raises when any step fails, and the sweep logs it and moves on. One difference from the
route: the route logs a media failure and carries on, because the person who pressed Delete shouldn't see an error
after the records are already gone. The reaper doesn't need that: a failure leaves the run in place, and the next
sweep tries again.

Finding the run's artifacts: `Artifact.belongs_to_run` matches `source.automation_run_id` or
`source.conversation_id`; a run with no conversation matches only by run id. `ArtifactRepository.iter_in` pages through
the member's `Artifact#` rows, and `RunDeletion` reads them once per member per sweep.

### What stays behind

A person needs to see that runs went, such as "10 runs removed in the last 30 days", so each removed run leaves a
reference, and its automation keeps a count.

| Item | Key | Holds |
| --- | --- | --- |
| Reference | `pk=Automation#{id}`, `sk=PurgedRun#{purged_at}#{run_id}` | run and automation ids, status, `created_at`, `completed_at`, `purged_at`; nothing the run held. TTL one year |
| Count | `pk=Automation#{id}`, `sk=PurgedRunCount` | `removed`, the all-time total, which outlives the references |

The reference and the count are written in the transaction that deletes the run item, conditioned on the item still
existing. A sweep that fails earlier records nothing, and two replicas removing the same run count it once.

`GET /automations/{id}/purged-runs?days=30` (1 to 365, `automations:Get`) returns `{days, removed, removed_total}`:
`removed` counts the references in the period with a key range, `removed_total` reads the count item. The Runs
drawer and the run inspector's Runs dialog show it once something has been removed. The references aren't listed
anywhere yet.

### 5. One conversation cascade

The body of the `DELETE /conversations/{id}` route now lives in `api/src/conversations/deletion.py`, and the route
calls it. In order: documents (`ConversationFilesError` if they can't be deleted, before anything else is touched),
every `images[].s3_key` and `image_attachments[].s3_key` of its messages plus the conversation's media prefix,
messages, reports, record (`ConversationDeletionError`).

Deleting by key fixes the leak: images from a second agent in a run, or from a chat whose agent was switched, are now
deleted. The route keeps its responses (503 for documents, 500 for the record, a log line for media). The reaper passes
`media_required=True`, so a media failure keeps the messages, and their keys, for the next sweep.

`delete_objects` reports refused objects in its response instead of raising. The shared `common/s3.delete_prefix`
raises for them, so nothing takes them for gone.

### 6. The reaper

`SchedulerRuntime.start` adds `internal:automation-run-retention`, hourly, running `RunRetentionSweep().sweep()` on a
worker thread because boto3 is synchronous and live chat heartbeats share the event loop.

If more than one API replica runs the reaper, two sweeps can pick the same run. Every deletion step is idempotent, so
the worst case is duplicated calls.

### 7. The dashboard

`AutomationRunRetentionCard` sits after Image Generation on the Settings page. It renders the form with `SchemaForm`
for admins, shows members the policy, warns what is deleted and that it can't be undone, and asks for confirmation
before turning purging on or shortening retention. The automation's Runs drawer says how long runs are kept when
retention is on, and the public docs describe it.

## Data model and contracts

```mermaid
erDiagram
    ACCOUNT ||--o| RUN_RETENTION : "has"
    ACCOUNT ||--o{ AUTOMATION : "owns"
    AUTOMATION ||--o{ AUTOMATION_RUN : "keeps for N days"
    AUTOMATION_RUN ||--o{ NODE_RESULT : "steps"
    AUTOMATION ||--o{ PURGED_RUN : "references to removed runs"
    AUTOMATION_RUN ||--|| AUTOMATION_CONVERSATION : "runs in"
    AUTOMATION_CONVERSATION ||--o{ ARTIFACT : "source.conversation_id"

    RUN_RETENTION {
        string partition_key "Account#{account_id}"
        string sort_key "AutomationRunRetention"
        bool enabled
        int retention_days "1..3650, default 30"
        string gsi2_pk "AutomationRunRetention#enabled (only when enabled)"
        string gsi2_sk "Account#{account_id}"
        string updated_by
        string updated_at
    }
```

The keys are called `partition_key`/`sort_key` here because Mermaid's `erDiagram` reserves `pk`. In DynamoDB they
are `pk`/`sk`.

Contract changes:

- `AutomationRepository`: `iter_runs_created_before(automation_id, cutoff)`, `purge_run(run, purged_at)`,
  `count_purged_runs(automation_id, since)` and `total_purged_runs(automation_id)`.
- `ArtifactRepository.iter_in(partition)`, `ArtifactStorage.delete_prefix`, `Artifact.belongs_to_run`.
- `ConversationMediaStorage.delete_object(key)`.
- New settings, with defaults in code:

| Setting | Env | Default |
| --- | --- | --- |
| `automation_run_retention_sweep_interval_seconds` | `AUTOMATION_RUN_RETENTION_SWEEP_INTERVAL_SECONDS` | `3600` |
| `automation_run_retention_max_deletions_per_sweep` | `AUTOMATION_RUN_RETENTION_MAX_DELETIONS_PER_SWEEP` | `500` |

No Terraform change: the table, gsi2 and the media bucket already exist, and the reaper runs only on Railway.

## Implementation map

| Area | Code |
| --- | --- |
| Setting, form, sweep | `api/src/automations/retention.py` |
| Run cascade | `api/src/automations/run_deletion.py` |
| Run storage, references and counts | `api/src/automations/repository.py`, `PurgedRun` in `automations/models.py` |
| Routes | `api/src/automations/router.py` |
| Conversation cascade | `api/src/conversations/deletion.py` |
| S3 prefix delete | `api/src/common/s3.py` |
| Reaper | `api/src/scheduler/runtime.py` |
| Settings card | `spa/src/pages/dashboard/AutomationRunRetentionCard.tsx` |
| Runs drawer note, confirm rule | `spa/src/pages/dashboard/automations/` |
| Public docs | `spa/src/pages/docs/Automations.tsx` |

## Rollout and compatibility

1. Retention is off for every account until an admin turns it on, so the deploy deletes nothing by itself.
2. The conversation route's one behaviour change: it now deletes media from every agent in the conversation.
3. Existing artifacts need no backfill; they are matched by the `source` they already carry. One that recorded neither
   field stays, which is the safe side.
4. Turning retention on removes the backlog over several hourly sweeps (500 runs each by default).

## Validation

`api/tests/test_automations_run_retention.py` covers the setting and its permissions, which runs go (age, live and
abandoned runs, deleted automations, the sweep budget), that a purged run leaves nothing behind, and that a run which
fails to delete is finished by a later sweep, plus the references and counts (period, total, counted once,
another account refused). The confirm rule is tested in
`spa/src/pages/dashboard/automations/runRetention.test.ts`.

Manual check: turn retention on for a local account with runs older than the cutoff, call
`RunRetentionSweep().sweep()` from a shell, and look at the Runs drawer, the Artifacts page and the S3 prefixes.

## Alternatives and decisions

- **Keeping the newest N runs** instead of N days. It bounds storage per automation, but the requirement is an age.
- **A link item per artifact** (`pk=CONVERSATION#{cid}`, `sk=ARTIFACT#{id}`) instead of reading the member's
  artifacts. An exact lookup, but it needs a second write on every save and a backfill. Switch if one member's
  artifact list grows into the tens of thousands.
- **DynamoDB TTL on run items.** It would delete the run item first, which orphans S3 objects and artifacts, and it
  can lag by days. Rejected.
- **S3 lifecycle rules.** They don't know about artifacts or DynamoDB rows.
- **Deleting when a run completes.** It puts deletion on the run's own path and never catches up on an automation that
  no longer runs. A reaper is how this codebase does recurring work.
- **A different number of days per automation.** Could be an optional field on `Automation` that overrides the
  account's value. Left out until asked for.

## Related documentation

- [Automations module](../api/docs/LLD-automations-module.md): run persistence and keys.
- [Automation run inspector](LLD-automation-run-inspector.md): step event logs in S3.
- [Scheduler architecture](../api/docs/LLD-scheduler-architecture.md): reapers and the in-process runtime.
- [Documents](LLD-documents.md): reverse-order deletion that the run cascade follows.
- [Upload file artifacts](../api/docs/LLD-upload-file-artifact-skill.md): how runs save files as artifacts.
