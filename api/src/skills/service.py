from __future__ import annotations

import json
from collections.abc import Iterator
from typing import TYPE_CHECKING, Any, Optional

from pydantic import ValidationError

from src.accounts.owner import Owner
import src.form_models as form_models
from src.agents.tool_audit import ToolCallAuditMessage
from src.agents.tool_runtime.current_call import current_consent_grant, current_tool_call_id
from src.agents.tool_runtime.jobs import ToolJobService
from src.messages.models import Message
from src.connectors.service import ConnectorService, connector_id_for_provider, get_connector_service
from src.form_options import FormOptionsContext, hydrate_form_options, validate_form_options
from src.skills.disclosure import DisclosureRequest, disclose
from src.skills.identity import installed_skill_id_for
from src.skills.lifecycle import SkillLifecycleRunner
from src.settings.agent2agent_policy import Agent2AgentPolicy, Agent2AgentPolicyError
from src.settings.repository import ProviderSettingsRepository, get_provider_settings_repository
from src.skills.models import (
    INSTALL_DESCRIPTION_FIELD,
    INSTALL_DESCRIPTION_MAX,
    INSTALL_TITLE_FIELD,
    INSTALL_TITLE_MAX,
    ActorKind,
    AgentSkill,
    InstalledSkillResponse,
    LoadedSkill,
    LoadedSkillRuntimeAction,
    LoadedSkillRuntimeActionSummary,
    LoadedSkillRuntimeResponse,
    SkillCatalogItemResponse,
    SkillConnectorDependency,
    SkillActionManifest,
    SkillManifest,
)
from src.skills.oauth_providers import get_skill_oauth_provider
from src.skills.registry import SkillRegistry, get_skill_registry, is_secret_input
from src.skills.runtime_context import action_context, as_tool_result
from src.skills.repository import AgentSkillRepository, get_agent_skill_repository
from src.skills.requirements import requirement_statuses, unmet_requirements
from src.consent.models import SkillActionSubject, skill_key
from src.consent.repository import ConsentRepository

if TYPE_CHECKING:
    from src.consent.models import ConsentRequest


def _resolved_description(given: str | None, existing: AgentSkill | None, manifest: SkillManifest) -> str:
    """The description the install keeps: the one given (empty clears it), else its current one, else the skill's."""
    if given is not None:
        return given
    return existing.skill_description if existing else manifest.description


class SkillService:
    def __init__(
        self,
        registry: Optional[SkillRegistry] = None,
        repository: Optional[AgentSkillRepository] = None,
        provider_settings_repository: Optional[ProviderSettingsRepository] = None,
        connector_service: Optional[ConnectorService] = None,
        lifecycle_runner: Optional[SkillLifecycleRunner] = None,
        agent2agent_policy: Optional[Agent2AgentPolicy] = None,
    ):
        self.registry = registry or get_skill_registry()
        self.repository = repository or get_agent_skill_repository()
        self.provider_settings_repository = provider_settings_repository or get_provider_settings_repository()
        self.connector_service = connector_service or get_connector_service()
        self.lifecycle_runner = lifecycle_runner or SkillLifecycleRunner(self.registry)
        self.agent2agent_policy = agent2agent_policy or Agent2AgentPolicy()

    def list_catalog(self, account_id: str | None = None) -> list[SkillCatalogItemResponse]:
        """The skills, with whether the account has connected what each needs."""
        items: list[SkillCatalogItemResponse] = []
        for loaded in self.registry.list():
            oauth_provider_name = loaded.manifest.oauth_provider_name if loaded.manifest.requires_oauth else None
            connector_dependencies = list(loaded.manifest.connectors)
            connector_id = connector_id_for_provider(oauth_provider_name)
            if connector_id and not any(item.connector_id == connector_id for item in connector_dependencies):
                connector_dependencies.append(SkillConnectorDependency(connector_id=connector_id))
            manifest_for_status = loaded.manifest.model_copy(
                update={"connectors": connector_dependencies}
            )
            if not self.connector_service.is_offered(manifest_for_status):
                continue
            requirements = requirement_statuses(loaded.manifest, account_id)
            requirements_unmet = any(not status.met for status in requirements)
            oauth_connected: bool | None = None
            oauth_provider = get_skill_oauth_provider(oauth_provider_name)
            if oauth_provider_name and account_id:
                oauth_connected = (
                    self.provider_settings_repository.find_by_provider(account_id, oauth_provider_name) is not None
                )
            items.append(
                SkillCatalogItemResponse(
                    skill_id=loaded.manifest.id,
                    namespace=loaded.manifest.namespace,
                    name=loaded.manifest.name,
                    description=loaded.manifest.description,
                    action_names=[a.name for a in loaded.manifest.actions],
                    has_form=bool(loaded.manifest.form),
                    requires_oauth=loaded.manifest.requires_oauth,
                    oauth_provider_name=oauth_provider_name,
                    oauth_connected=oauth_connected,
                    oauth_start_path=oauth_provider.start_path if oauth_provider else None,
                    connectors=self.connector_service.statuses_for_manifest(
                        manifest_for_status,
                        account_id,
                    ),
                    requirements=requirements,
                    available=not requirements_unmet
                    and (
                        not self.connector_service.missing_required_connectors(manifest_for_status, account_id)
                        if account_id
                        else not manifest_for_status.connectors
                    ),
                    repeatable=loaded.manifest.repeatable,
                    owner_only=loaded.manifest.runs_only_for_owner,
                )
            )
        return items

    def get_install_schema(
        self, skill_id: str, submit_path: str, owner: Owner | None = None, *, with_identity: bool = False
    ) -> form_models.Form:
        """`with_identity` adds the Title and Description fields the dashboard asks for on every install."""
        form = self.registry.install_form(skill_id, submit_path)
        if with_identity:
            form = form.model_copy(update={"form_inputs": [*self._identity_inputs(skill_id), *form.form_inputs]})
        if not owner:
            return form
        return hydrate_form_options(form, FormOptionsContext(owner=owner))

    def _identity_inputs(self, skill_id: str) -> list[form_models.FormInput]:
        loaded = self.registry.get(skill_id)
        if not loaded:
            raise ValueError(f"Unknown skill: {skill_id}")
        return [
            form_models.FormInput(
                input_type=form_models.FormInputType.TEXT,
                name=INSTALL_TITLE_FIELD,
                label="Title",
                value=loaded.manifest.name,
                validation=form_models.FormInputValidation(min_length=1, max_length=INSTALL_TITLE_MAX),
                attr={"placeholder": loaded.manifest.name},
            ),
            form_models.FormInput(
                input_type=form_models.FormInputType.TEXT_AREA,
                name=INSTALL_DESCRIPTION_FIELD,
                label="Description",
                value=loaded.manifest.description,
                validation=form_models.FormInputValidation(max_length=INSTALL_DESCRIPTION_MAX),
                attr={
                    "optional": "true",
                    "rows": "3",
                    "help_text": "Your agent sees this title and description and uses them to decide when to use "
                    "this skill. Keep them short and specific.",
                },
            ),
        ]

    def check_install(
        self,
        *,
        skill_id: str,
        owner: Owner,
        raw_config: dict[str, Any],
        enabled: bool = True,
        available_to: list[ActorKind] | None = None,
        pending_fields: set[str] | None = None,
    ) -> tuple[LoadedSkill, dict[str, Any]]:
        """Everything an install checks, without installing. Raises ValueError with a user-facing reason. `owner` is
        the agent's owner: its pickers list their agents, and its credentials are their account's.

        `pending_fields` name settings whose value the same request is about to create (a blueprint's new agent),
        so their options can't be checked yet; everything else is."""
        loaded = self.registry.get(skill_id)
        if not loaded:
            raise ValueError(f"Unknown skill: {skill_id}")
        if available_to and loaded.manifest.runs_only_for_owner and set(available_to) != {ActorKind.OWNER}:
            raise ValueError(f"{loaded.manifest.name} uses your own accounts or credentials, so only you can use it")

        if enabled and loaded.manifest.requires_oauth and loaded.manifest.oauth_provider_name:
            provider_settings = self.provider_settings_repository.find_by_provider(
                owner.account_id,
                loaded.manifest.oauth_provider_name,
            )
            if not provider_settings:
                raise ValueError(
                    f"{loaded.manifest.name} requires a connected {loaded.manifest.oauth_provider_name} account before installation"
                )
        missing_connectors = (
            self.connector_service.missing_required_connectors(loaded.manifest, owner.account_id) if enabled else []
        )
        if missing_connectors:
            raise ValueError(
                f"{loaded.manifest.name} requires connected connector(s): {', '.join(missing_connectors)}"
            )
        if enabled and (unmet := unmet_requirements(loaded.manifest, owner.account_id)):
            raise ValueError(f"{loaded.manifest.name} needs {'; and '.join(status.needs for status in unmet)}")

        return loaded, self.validate_install_config(skill_id, owner, raw_config, pending_fields)

    def install_skill(
        self,
        *,
        agent_id: str,
        skill_id: str,
        owner: Owner,
        raw_config: dict[str, Any],
        enabled: bool = True,
        available_to: list[ActorKind] | None = None,
        installed_by: str | None = None,
        title: str | None = None,
        description: str | None = None,
    ) -> AgentSkill:
        """`owner` is the agent's owner; `installed_by` the user_id of whoever installs it (the owner by default).
        `available_to=None` keeps the audience of an existing install (owner only for a new one).

        `title` and `description` are what the agent reads for this install. Left out, an existing install keeps
        its own and a new one takes the skill's name and description; an empty `description` clears it."""
        loaded, normalized = self.check_install(
            skill_id=skill_id,
            owner=owner,
            raw_config=raw_config,
            enabled=enabled,
            available_to=available_to,
        )
        secret_fields = self.registry.secret_fields(skill_id)
        plain_config = {k: v for k, v in normalized.items() if k not in secret_fields}
        secret_config = {k: v for k, v in normalized.items() if k in secret_fields}
        installed_skill_id = installed_skill_id_for(loaded.manifest, normalized)
        existing = self.repository.find_by_id(agent_id, installed_skill_id)

        return self.repository.upsert_with_config(
            agent_id=agent_id,
            installed_skill_id=installed_skill_id,
            skill_id=skill_id,
            namespace=loaded.manifest.namespace,
            skill_name=title or (existing.skill_name if existing else loaded.manifest.name),
            skill_description=_resolved_description(description, existing, loaded.manifest),
            enabled=enabled,
            installed_by=installed_by or owner.user_id,
            plain_config=plain_config,
            secret_config=secret_config,
            secret_fields=sorted(secret_fields),
            available_to=(
                sorted({ActorKind.OWNER, *available_to}, key=list(ActorKind).index)
                if available_to is not None
                else existing.available_to if existing else None
            ),
        )

    def validate_install_config(
        self,
        skill_id: str,
        owner: Owner,
        raw_config: dict[str, Any],
        pending_fields: set[str] | None = None,
    ) -> dict[str, Any]:
        loaded = self.registry.get(skill_id)
        if not loaded:
            raise ValueError(f"Unknown skill: {skill_id}")

        normalized = self.registry.validate_config(skill_id, raw_config)
        validate_form_options(
            [field for field in loaded.manifest.form if field.name not in (pending_fields or set())],
            normalized,
            FormOptionsContext(owner=owner),
        )
        self._validate_skill_policy(skill_id, owner.account_id, normalized)
        return normalized

    def list_installed(self, agent_id: str) -> list[InstalledSkillResponse]:
        installed = self.repository.list_by_agent(agent_id)
        return [self.to_installed_response(item) for item in installed]

    def to_installed_response(self, item: AgentSkill) -> InstalledSkillResponse:
        loaded = self.registry.get(item.skill_id)
        requires_oauth = loaded.manifest.requires_oauth if loaded else False
        oauth_provider_name = loaded.manifest.oauth_provider_name if loaded and loaded.manifest.requires_oauth else None
        return InstalledSkillResponse(
            installed_skill_id=item.installed_skill_id or item.skill_id,
            skill_id=item.skill_id,
            namespace=item.namespace,
            name=item.skill_name,
            description=item.skill_description,
            enabled=item.enabled,
            installed_at=item.installed_at,
            updated_at=item.updated_at,
            config=item.config,
            secret_fields=item.secret_fields,
            requires_oauth=requires_oauth,
            oauth_provider_name=oauth_provider_name,
            available_to=item.available_to,
            owner_only=loaded.manifest.runs_only_for_owner if loaded else True,
        )

    def uninstall(
        self,
        *,
        agent_id: str,
        installed_skill_id: str,
        owner: Owner,
        disconnect_oauth: bool = False,
    ) -> bool:
        """`disconnect_oauth` also removes the account's connection to the skill's provider: the caller has checked
        that whoever asks may manage the account's settings."""
        existing = self.repository.find_by_id(agent_id, installed_skill_id)
        if existing:
            self.lifecycle_runner.run_skill_delete(
                skill_id=existing.skill_id,
                installed_skill_id=existing.installed_skill_id or existing.skill_id,
                owner_email=owner.email,
                config=self.repository.get_runtime_config(existing),
                metadata={
                    "agent_id": agent_id,
                    "installed_skill": existing.model_dump(mode="json"),
                    "disconnect_oauth": disconnect_oauth,
                },
            )
        deleted = self.repository.delete(agent_id, installed_skill_id)
        # "Always allow" was for this install: a reinstall asks again
        ConsentRepository().forget_standing_starting(agent_id, skill_key(installed_skill_id, ""))
        if disconnect_oauth:
            loaded = self.registry.get(existing.skill_id) if existing else self.registry.get(installed_skill_id)
            oauth_provider_name = loaded.manifest.oauth_provider_name if loaded and loaded.manifest.requires_oauth else None
            if oauth_provider_name:
                self.provider_settings_repository.delete(owner.account_id, oauth_provider_name)
        return deleted

    def update_installed(
        self,
        *,
        agent_id: str,
        installed_skill_id: str,
        owner: Owner,
        enabled: bool | None,
        raw_config: dict[str, Any] | None,
        available_to: list[ActorKind] | None = None,
        title: str | None = None,
        description: str | None = None,
    ) -> AgentSkill:
        """`owner` is the agent's owner, whose agents and account the settings are checked against. A title or
        description left out stays as it is."""
        existing = self.repository.find_by_id(agent_id, installed_skill_id)
        if not existing:
            raise ValueError("Skill not installed for this agent")

        loaded = self.registry.get(existing.skill_id)
        if not loaded:
            raise ValueError("Skill not available")

        final_enabled = existing.enabled if enabled is None else enabled
        final_available_to = existing.available_to if available_to is None else available_to
        if loaded.manifest.runs_only_for_owner and set(final_available_to) != {ActorKind.OWNER}:
            raise ValueError(f"{loaded.manifest.name} uses your own accounts or credentials, so only you can use it")
        plain_config = dict(existing.config)
        secret_config: dict[str, Any] = {}

        if existing.encrypted_secrets:
            decrypted = self.repository.get_runtime_config(existing)
            for field_name in existing.secret_fields:
                if field_name in decrypted:
                    secret_config[field_name] = decrypted[field_name]

        if raw_config is not None:
            # Merge update payload with existing runtime config, validate complete shape, then split
            merged = self.repository.get_runtime_config(existing)
            secret_fields = self.registry.secret_fields(existing.skill_id)
            merged.update(_merge_secret_map_fields(merged, raw_config, secret_fields))
            normalized = self.registry.validate_config(existing.skill_id, merged)
            validate_form_options(
                loaded.manifest.form,
                normalized,
                FormOptionsContext(owner=owner),
            )
            self._validate_skill_policy(existing.skill_id, owner.account_id, normalized)
            next_installed_skill_id = installed_skill_id_for(loaded.manifest, normalized)
            if next_installed_skill_id != existing.installed_skill_id:
                raise ValueError("Repeatable skill identity fields cannot be changed")
            plain_config = {k: v for k, v in normalized.items() if k not in secret_fields}
            secret_config = {k: v for k, v in normalized.items() if k in secret_fields}
            secret_field_list = sorted(secret_fields)
        else:
            secret_field_list = existing.secret_fields

        return self.repository.upsert_with_config(
            agent_id=agent_id,
            installed_skill_id=existing.installed_skill_id or existing.skill_id,
            skill_id=existing.skill_id,
            namespace=loaded.manifest.namespace,
            skill_name=title or existing.skill_name,
            skill_description=_resolved_description(description, existing, loaded.manifest),
            enabled=final_enabled,
            installed_by=existing.installed_by,
            plain_config=plain_config,
            secret_config=secret_config,
            secret_fields=secret_field_list,
            available_to=sorted({ActorKind.OWNER, *final_available_to}, key=list(ActorKind).index),
        )

    def _validate_skill_policy(
        self,
        skill_id: str,
        account_id: str,
        normalized_config: dict[str, Any],
    ) -> None:
        if skill_id == "aws_cli":
            from src.skills.aws_cli.models import AwsCliConfig, parse_policy

            skill_config = AwsCliConfig.model_validate(normalized_config)
            parse_policy(skill_config.command_policy_yaml)
            return

        if skill_id != "agent2agent_client":
            return
        urls = _agent2agent_discovery_urls(normalized_config)
        if not urls:
            raise ValueError("At least one Agent2Agent registry URL is required")
        credential_urls = normalized_config.get("default_credentials")
        if isinstance(credential_urls, dict):
            urls.extend(str(key).strip() for key in credential_urls if str(key).strip())
        try:
            self.agent2agent_policy.validate_urls_for_account(account_id=account_id, urls=urls)
        except Agent2AgentPolicyError as exc:
            raise ValueError(str(exc)) from exc


def _agent2agent_discovery_urls(config: dict[str, Any]) -> list[str]:
    urls: list[str] = []
    registry_url = str(config.get("registry_url") or "").strip()
    if registry_url:
        urls.append(registry_url)
    registry_urls = config.get("registry_urls")
    if isinstance(registry_urls, str):
        urls.extend(line.strip() for line in registry_urls.replace(",", "\n").splitlines() if line.strip())
    elif isinstance(registry_urls, list):
        urls.extend(str(item).strip() for item in registry_urls if str(item).strip())
    return list(dict.fromkeys(urls))


class SkillRuntimeService:
    """Runtime behavior for MemGPT tool-based skill loading/execution."""

    _EXPOSE_TO_RUNTIME_ATTR = "expose_to_runtime"
    _USAGE_CONTEXT_LABEL_ATTR = "usage_context_label"
    _USAGE_CONTEXT_MAX_CHARS_ATTR = "usage_context_max_chars"
    _DEFAULT_USAGE_CONTEXT_MAX_CHARS = 600
    #: How many recently used skill actions keep their schemas in the system prompt.
    RECENT_ACTION_LIMIT = 5
    #: How many audit rows (newest first) to look through for them.
    RECENT_AUDIT_WINDOW = 20

    def __init__(
        self,
        skill_service: Optional[SkillService] = None,
        repository: Optional[AgentSkillRepository] = None,
        tool_job_service: Optional[ToolJobService] = None,
    ):
        self.skill_service = skill_service or SkillService()
        self.repository = repository or get_agent_skill_repository()
        self.tool_job_service = tool_job_service or ToolJobService(
            skill_repository=self.repository,
            skill_registry=self.skill_service.registry,
        )

    def list_enabled(self, agent_id: str) -> list[AgentSkill]:
        return [s for s in self.repository.list_by_agent(agent_id) if s.enabled]

    def list_usable(self, agent_id: str, actor_kind: ActorKind) -> list[AgentSkill]:
        """The enabled skills this actor may use; the model is never told about the rest."""
        return [skill for skill in self.list_enabled(agent_id) if self._usable_by(skill, actor_kind)]

    def _usable_by(self, skill: AgentSkill, actor_kind: ActorKind) -> bool:
        loaded = self.skill_service.registry.get(skill.skill_id)
        return loaded is not None and skill.usable_by(actor_kind, loaded.manifest)

    def _resolve_usable_skill(self, agent_id: str, requested_id: str, actor_kind: ActorKind) -> AgentSkill:
        installed = self._resolve_installed_skill(agent_id, requested_id)
        # One message for both cases, so a non-owner learns nothing about skills they can't use.
        if not installed or not installed.enabled or not self._usable_by(installed, actor_kind):
            raise ValueError(f"Skill '{requested_id}' is not installed/enabled for this agent")
        return installed

    async def handle_tool_call(
        self,
        *,
        tool_name: str,
        tool_input: dict[str, Any],
        agent_id: str,
        account_id: str,
        owner_id: str,
        owner_email: str,
        actor_email: str,
        actor_id: str,
        actor_kind: ActorKind,
        conversation_id: str,
        user_message_id: str | None = None,
    ) -> str:
        """`account_id` and `owner_id` are the agent's: its skills run as its owner, on its account's connections."""
        if tool_name == "load_skill":
            installed_skill_id = str(tool_input.get("skill_id", "")).strip()
            if not installed_skill_id:
                raise ValueError("Missing required argument: skill_id")

            installed = self._resolve_usable_skill(agent_id, installed_skill_id, actor_kind)

            loaded = self.skill_service.registry.get(installed.skill_id)
            if not loaded:
                raise ValueError(f"Skill '{installed.skill_id}' is not available")

            manifest = loaded.manifest.as_seen_by(actor_kind)
            payload = self._build_loaded_skill_runtime_payload(
                installed,
                manifest,
                DisclosureRequest(
                    manifest=manifest,
                    actions=tool_input.get("actions") or None,
                    query=tool_input.get("query") or None,
                ),
            )
            return json.dumps(
                payload.model_dump(mode="json", by_alias=True, exclude_defaults=True),
                ensure_ascii=True,
            )

        if tool_name == "check_tool_job":
            job_id = str(tool_input.get("job_id", "")).strip()
            if not job_id:
                raise ValueError("Missing required argument: job_id")
            result = self.tool_job_service.check_job_for_agent(
                job_id=job_id,
                account_id=account_id,
                owner_id=owner_id,
                owner_email=owner_email,
                actor_email=actor_email,
                agent_id=agent_id,
                conversation_id=conversation_id,
            )
            return json.dumps(result, ensure_ascii=True)

        if tool_name == "execute_skill_action":
            installed_skill_id = str(tool_input.get("skill_id", "")).strip()
            action_name = str(tool_input.get("action", "")).strip()
            arguments = tool_input.get("arguments")
            run_async = bool(tool_input.get("async", False))
            if not isinstance(arguments, dict):
                raise ValueError("'arguments' must be an object")
            if not installed_skill_id or not action_name:
                raise ValueError("Missing required arguments: skill_id and action")

            installed = self._resolve_usable_skill(agent_id, installed_skill_id, actor_kind)

            context = action_context(
                skill_id=installed.skill_id,
                installed_skill_id=installed.installed_skill_id or installed.skill_id,
                agent_id=agent_id,
                account_id=account_id,
                owner_id=owner_id,
                owner_email=owner_email,
                actor_email=actor_email,
                actor_id=actor_id,
                actor_kind=actor_kind,
                conversation_id=conversation_id,
                user_message_id=user_message_id,
                tool_call_id=current_tool_call_id.get(),
                consent_grant=current_consent_grant.get(),
            )
            if run_async:
                job = self.tool_job_service.start_skill_action_job(
                    account_id=account_id,
                    owner_id=owner_id,
                    actor_email=actor_email,
                    actor_id=actor_id,
                    agent_id=agent_id,
                    conversation_id=conversation_id,
                    user_message_id=user_message_id,
                    skill_id=installed.skill_id,
                    installed_skill_id=installed.installed_skill_id or installed.skill_id,
                    action=action_name,
                    arguments=arguments,
                    context=context,
                )
                return json.dumps(job.to_start_payload(), ensure_ascii=True)

            config = self.repository.get_runtime_config(installed)
            result = await self.skill_service.registry.execute_action(
                skill_id=installed.skill_id,
                action_name=action_name,
                arguments=arguments,
                config=config,
                context=context,
            )
            return as_tool_result(result)

        raise ValueError(f"Unknown skill runtime tool: {tool_name}")

    def action_needing_consent(
        self, agent_id: str, requested_id: str, action_name: str, actor_kind: ActorKind
    ) -> tuple[AgentSkill, SkillActionManifest] | None:
        """The install and action a call names, when that action needs the person's consent.

        A call that names nothing usable is not the consent gate's to answer: it runs, and fails as it always has.
        """
        try:
            installed = self._resolve_usable_skill(agent_id, requested_id, actor_kind)
            _, action = self.skill_service.registry.find_action(installed.skill_id, action_name)
        except ValueError:
            return None
        return (installed, action) if action.consent else None

    def consent_actions(self, agent_id: str) -> list[tuple[str, AgentSkill, SkillActionManifest]]:
        """Every action of the agent's enabled skills that needs consent, by its consent key."""
        found = []
        for installed in self.list_enabled(agent_id):
            loaded = self.skill_service.registry.get(installed.skill_id)
            for action in loaded.manifest.actions if loaded else []:
                if action.consent:
                    found.append((skill_key(installed.installed_skill_id or installed.skill_id, action.name), installed, action))
        return found

    async def preview_action(
        self, installed: AgentSkill, action: SkillActionManifest, arguments: dict[str, Any], context: dict[str, Any]
    ) -> Any:
        """Run the action's preview handler with the install's config, as the action itself would run."""
        return await self.skill_service.registry.preview_action(
            skill_id=installed.skill_id,
            action_name=action.name,
            arguments=arguments,
            config=self.repository.get_runtime_config(installed),
            context=context,
        )

    async def run_consented(self, request: "ConsentRequest") -> str:
        """Run the call the person approved, with their edits, as the agent's owner, under that approval.

        Always synchronous, whatever the model asked: the person is waiting for the result.
        """
        subject = request.subject
        if not isinstance(subject, SkillActionSubject):
            raise ValueError("Not a skill action")
        installed = self._resolve_usable_skill(request.agent_id, subject.installed_skill_id, ActorKind.OWNER)
        context = action_context(
            skill_id=installed.skill_id,
            installed_skill_id=installed.installed_skill_id or installed.skill_id,
            agent_id=request.agent_id,
            account_id=request.account_id,
            owner_id=request.owner_id,
            owner_email=request.owner_email,
            actor_email=request.actor_email,
            actor_id=request.actor_id,
            actor_kind=ActorKind.OWNER,
            conversation_id=request.conversation_id,
            user_message_id=request.user_message_id,
            tool_call_id=request.tool_use_id,
            consent_grant=f"consent:{request.consent_id}",
        )
        result = await self.skill_service.registry.execute_action(
            skill_id=installed.skill_id,
            action_name=subject.action,
            arguments=request.arguments_to_run,
            config=self.repository.get_runtime_config(installed),
            context=context,
        )
        return as_tool_result(result)

    def recent_actions(
        self,
        audit: list[Message],
        enabled_skills: list[AgentSkill],
    ) -> list[LoadedSkillRuntimeResponse]:
        """The skill actions this conversation used most recently, grouped by skill.

        Tool results live for one turn only, so without this the agent reloads the
        same schemas every turn. The audit trail says which actions were used; the
        schemas come from today's manifests, so uninstalled skills and renamed
        actions drop out on their own.
        """
        installed = {skill.installed_skill_id or skill.skill_id: skill for skill in enabled_skills}
        picked: dict[str, tuple[AgentSkill, SkillManifest, list[SkillActionManifest]]] = {}
        count = 0
        for installed_skill_id, action_name in _skill_actions_used(audit):
            skill = installed.get(installed_skill_id) or self._only_install_of(installed, installed_skill_id)
            loaded = self.skill_service.registry.get(skill.skill_id) if skill else None
            action = loaded.manifest.find_action(action_name) if loaded else None
            if skill is None or loaded is None or action is None:
                continue
            _, _, actions = picked.setdefault(
                skill.installed_skill_id or skill.skill_id, (skill, loaded.manifest, [])
            )
            if action in actions:
                continue
            actions.append(action)
            count += 1
            if count == self.RECENT_ACTION_LIMIT:
                break

        recent = [
            LoadedSkillRuntimeResponse(
                skill_id=installed_skill_id,
                prompt=self._build_loaded_skill_prompt(skill, manifest),
                actions=[LoadedSkillRuntimeAction.of(action) for action in actions],
            )
            for installed_skill_id, (skill, manifest, actions) in picked.items()
        ]
        return recent

    @staticmethod
    def _only_install_of(installed: dict[str, AgentSkill], skill_id: str) -> AgentSkill | None:
        """The install a base skill id refers to, when there is exactly one (as _resolve_installed_skill)."""
        matches = [skill for skill in installed.values() if skill.skill_id == skill_id]
        return matches[0] if len(matches) == 1 else None

    def _resolve_installed_skill(self, agent_id: str, requested_id: str) -> AgentSkill | None:
        installed = self.repository.find_by_id(agent_id, requested_id)
        if installed:
            return installed

        matches = [
            item
            for item in self.repository.list_by_agent(agent_id)
            if item.skill_id == requested_id and item.enabled
        ]
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            ids = ", ".join(sorted(item.installed_skill_id or item.skill_id for item in matches))
            raise ValueError(
                f"Skill '{requested_id}' has multiple installed instances. Use one of: {ids}"
            )
        return None

    def _build_usage_context(self, skill: AgentSkill) -> list[dict[str, str]]:
        loaded = self.skill_service.registry.get(skill.skill_id)
        if not loaded:
            return []

        summary: list[dict[str, str]] = []
        for input_def in loaded.manifest.form:
            attr = input_def.attr or {}
            if is_secret_input(input_def):
                continue
            if attr.get(self._EXPOSE_TO_RUNTIME_ATTR, "false").lower() != "true":
                continue

            value = skill.config.get(input_def.name)
            rendered = self._render_usage_context_value(value, attr)
            if not rendered:
                continue

            summary.append(
                {
                    "name": input_def.name,
                    "label": attr.get(self._USAGE_CONTEXT_LABEL_ATTR) or input_def.label,
                    "value": rendered,
                }
            )
        return summary

    def _build_loaded_skill_runtime_payload(
        self,
        installed: AgentSkill,
        manifest: SkillManifest,
        request: DisclosureRequest,
    ) -> LoadedSkillRuntimeResponse:
        disclosed = disclose(request)
        return LoadedSkillRuntimeResponse(
            skill_id=installed.installed_skill_id or installed.skill_id,
            prompt=self._build_loaded_skill_prompt(installed, manifest),
            actions=[LoadedSkillRuntimeAction.of(action) for action in disclosed.actions],
            action_index=(
                {
                    group: [LoadedSkillRuntimeActionSummary(name=name, summary=summary) for name, summary in entries]
                    for group, entries in disclosed.index.items()
                }
                if disclosed.index is not None
                else None
            ),
            unknown_actions=disclosed.unknown,
            suggestions=disclosed.suggestions,
        )

    def _build_loaded_skill_prompt(self, installed: AgentSkill, manifest: SkillManifest) -> str:
        parts = [manifest.system_prompt.strip()]
        usage_context = self._build_usage_context(installed)
        if usage_context:
            parts.append(
                "Installed configuration:\n"
                + "\n".join(f"- {item['label']}: {item['value']}" for item in usage_context)
            )
        return "\n\n".join(part for part in parts if part)

    def _render_usage_context_value(self, value: Any, attr: dict[str, str]) -> str:
        if value is None or value == "":
            return ""

        if isinstance(value, str):
            rendered = value.strip()
        else:
            rendered = json.dumps(value, ensure_ascii=True, sort_keys=True)

        if not rendered:
            return ""

        max_chars = self._parse_positive_int(
            attr.get(self._USAGE_CONTEXT_MAX_CHARS_ATTR),
            self._DEFAULT_USAGE_CONTEXT_MAX_CHARS,
        )
        if len(rendered) <= max_chars:
            return rendered
        return f"{rendered[: max_chars - 1].rstrip()}..."

    @staticmethod
    def _parse_positive_int(value: str | None, default: int) -> int:
        if not value:
            return default
        try:
            parsed = int(value)
        except ValueError:
            return default
        return parsed if parsed > 0 else default


def _skill_actions_used(audit: list[Message]) -> Iterator[tuple[str, str]]:
    """(skill id, action name) for each successful skill action call or schema load, newest first."""
    for message in audit:
        try:
            call = ToolCallAuditMessage.model_validate_json(message.content)
        except ValidationError:
            continue
        if not call.success:
            continue
        skill_id = str(call.tool_args.get("skill_id") or "").strip()
        if not skill_id:
            continue
        if call.tool_name == "execute_skill_action":
            action = str(call.tool_args.get("action") or "").strip()
            if action:
                yield skill_id, action
        elif call.tool_name == "load_skill":
            for action in call.tool_args.get("actions") or []:
                if isinstance(action, str) and action.strip():
                    yield skill_id, action.strip()


def get_skill_service() -> SkillService:
    return SkillService()


def _merge_secret_map_fields(
    existing_config: dict[str, Any],
    raw_config: dict[str, Any],
    secret_fields: set[str],
) -> dict[str, Any]:
    merged = dict(raw_config)
    for field_name in secret_fields:
        existing_value = existing_config.get(field_name)
        incoming_value = raw_config.get(field_name)
        if isinstance(existing_value, dict) and isinstance(incoming_value, dict):
            merged[field_name] = {
                **existing_value,
                **{
                    str(key): value
                    for key, value in incoming_value.items()
                    if str(key).strip() and str(value).strip()
                },
            }
    return merged
