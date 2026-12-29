from dataclasses import dataclass, replace
from typing import Any, ClassVar, Mapping, Optional
from uuid import uuid4

from src.accounts.owner import Owner
from src.knowledge.access import owned_kb
from src.agents.access import owner_of
from src.agents.models import Agent, CreateAgentRequest
from src.agents.repository import AgentRepository
from src.agents.instructions import macro_arguments
from src.agents.service import AgentService, validate_model_choice
from src.blueprints.commands import Command, Reversibility, Undo, Use, undo_action
from src.blueprints.issues import BlueprintIssue
from src.blueprints.kinds.lead_form import missing_lead_forms
from src.blueprints.kinds.widget_key import WidgetKeyKind
from src.blueprints.kinds.base import (
    Action,
    AppliedResource,
    ApplyContext,
    Change,
    Existing,
    Found,
    ManagedKind,
    NotFound,
    PlanContext,
    Usage,
    one_line,
    reconcile_context,
)
from src.blueprints.reconcile import Context, Outcome, reconcile
from src.blueprints.references import Reference, skill_references
from src.blueprints.skills_schema import skill_variants
from src.blueprints.spec import AgentSpec, MemoryBlockSpec, SkillEntry, lead_form_resource
from src.connectors.mcp.repository import get_mcp_connection_repository
from src.connectors.mcp.service import get_mcp_connector_service
from src.knowledge.models import KnowledgeBaseStatus
from src.knowledge.repository import AgentKnowledgeBaseRepository
from src.memory.models import MemoryBlockDefinition
from src.memory.repository import MemoryRepository
from src.settings.repository import get_provider_settings_repository
from src.skills.models import ActorKind, AgentSkill
from src.skills.identity import installed_skill_id_for
from src.skills.registry import get_skill_registry
from src.skills.repository import AgentSkillRepository
from src.skills.service import SkillService

#: The only architecture that uses knowledge bases and skills, so blueprints don't offer a choice.
BLUEPRINT_ARCHITECTURE = "krishna-memgpt"


def _owned_agent(agent_id: str, owner: Owner, repository: Optional[AgentRepository] = None) -> Optional[Agent]:
    """One of this member's agents in their account: a blueprint changes only what its owner owns."""
    agent = (repository or AgentRepository()).find_in_account(owner.account_id, agent_id)
    return agent if agent and agent.owner_id == owner.user_id else None


def _found(agent: Agent, links: Optional[dict[str, str]] = None) -> Found:
    return Found(
        id=agent.agent_id,
        name=agent.agent_name,
        summary=one_line(agent.agent_description or agent.agent_persona),
        record=agent,
        links=links or {},
    )


def skill_audience(entry: SkillEntry) -> list[ActorKind] | None:
    return [ActorKind(value) for value in entry.available_to] or None


def skill_config(entry: SkillEntry, agent_ids: dict[str, str] | None = None) -> dict[str, Any]:
    """The entry's settings, with any Agent named by its blueprint name swapped for that agent's id."""
    config = {key: value for key, value in (entry.config or {}).items() if value is not None}
    variant = skill_variants().get(entry.id)
    for field_name in variant.agent_fields if variant else []:
        value = config.get(field_name)
        if isinstance(value, str) and agent_ids and value in agent_ids:
            config[field_name] = agent_ids[value]
    return config


def install_key(entry: SkillEntry, config: dict[str, Any]) -> str:
    """The install this entry is: the skill id, or for a skill that can be installed more than once, the id its
    identifying settings give (two `send_email` entries to different recipients are two installs)."""
    loaded = get_skill_registry().get(entry.id)
    if loaded is None:
        return entry.id
    try:
        normalized = get_skill_registry().validate_config(entry.id, config)
    except ValueError:
        normalized = config
    return installed_skill_id_for(loaded.manifest, normalized)


def pending_agents(entry: SkillEntry, config: dict[str, Any], new_agents: set[str]) -> set[str]:
    """Settings that still name an Agent this blueprint is about to create, so there's no id to check yet."""
    variant = skill_variants().get(entry.id)
    return {name for name in (variant.agent_fields if variant else []) if config.get(name) in new_agents}


def _count(n: int, text: str) -> str:
    return text.format(n=n) + ("s" if n > 1 else "")


def _skill_entry(installed: AgentSkill) -> Optional[dict[str, Any]]:
    """An install as a blueprint's skill entry, or None for one a blueprint can't describe."""
    variant = skill_variants().get(installed.skill_id)
    if variant is None or variant.required_secrets:
        return None
    entry: dict[str, Any] = {"id": installed.skill_id}
    config = {key: value for key, value in installed.config.items() if key in variant.config_fields}
    if config:
        entry["config"] = config
    audience = [ActorKind(kind).value for kind in installed.available_to if ActorKind(kind) != ActorKind.OWNER]
    if audience and variant.shareable:
        entry["available_to"] = audience
    if not installed.enabled:
        entry["enabled"] = False
    return entry


def _entry(item: Any) -> SkillEntry:
    """A skill entry, from the blueprint or as `observe` wrote an install."""
    return item if isinstance(item, SkillEntry) else SkillEntry.model_validate(item)


def _skill_key(item: Any, ids: dict[str, str]) -> str:
    entry = _entry(item)
    return install_key(entry, skill_config(entry, ids))


def _skill_differs(item: Any, installed: Any, ids: dict[str, str]) -> bool:
    """Whether the entry asks for something different from the install. Config it doesn't mention is kept."""
    entry, there = _entry(item), _entry(installed)
    return (
        any(there.config.get(key) != value for key, value in skill_config(entry, ids).items())
        or set(entry.available_to) != set(there.available_to)
        or entry.enabled != there.enabled
    )


def _skill_uses(name: str, entry: SkillEntry) -> frozenset[str]:
    """The agents a skill setting names, which must exist before it's installed."""
    return frozenset(ref.target for ref in skill_references(name, [entry]))


def _memory_block(item: Any) -> MemoryBlockSpec:
    """A memory block, from the blueprint or as `observe` wrote one."""
    return item if isinstance(item, MemoryBlockSpec) else MemoryBlockSpec.model_validate(item)


def _memory_block_spec(block: MemoryBlockDefinition) -> dict[str, Any]:
    return {"name": block.block_name, "description": block.description, "word_limit": block.word_limit}


def _memory_blocks(agent_id: str, owner: Owner) -> list[MemoryBlockDefinition]:
    """The custom blocks in the owner's own memory with the agent, as its Memory page shows them. Memory is per user,
    keyed by email in the dashboard and in their chats; `human` and `persona` aren't a blueprint's to change."""
    return [block for block in MemoryRepository().get_block_definitions(agent_id, owner.email) if not block.is_default]


def _reconcile_context(ctx: PlanContext) -> Context:
    ids = ctx.ids()
    return replace(
        reconcile_context(ctx),
        keys={
            "skills": lambda item: _skill_key(item, ids),
            "memory_blocks": lambda item: _memory_block(item).name,
        },
        differs={
            "skills": lambda item, installed: _skill_differs(item, installed, ids),
            "memory_blocks": lambda item, there: _memory_block(item) != _memory_block(there),
        },
    )


def _applied(name: str, agent: Agent) -> AppliedResource:
    return AppliedResource(
        name=name, kind="Agent", id=agent.agent_id, attributes={"id": agent.agent_id, "name": agent.agent_name}
    )


def _label(skill_id: str) -> str:
    return skill_id.replace("_", " ")


# --- Commands -----------------------------------------------------------------------------------------------


@dataclass(kw_only=True)
class CreateAgent(Command):
    request: CreateAgentRequest
    #: Chosen when it's prepared, so the undo knows it even if the apply stops before the create returns.
    agent_id: str = ""

    reversibility: ClassVar[Reversibility] = Reversibility.COMPENSATABLE
    establishes: ClassVar[bool] = True
    creates: ClassVar[bool] = True

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        self.agent_id = self.agent_id or str(uuid4())
        return Undo("delete_new_agent", {"agent_id": self.agent_id})

    def run(self, ctx: ApplyContext) -> None:
        agent = AgentService().create(self.request, ctx.owner, agent_id=self.agent_id)
        ctx.applied[self.resource] = _applied(self.resource, agent)


@undo_action("delete_new_agent")
def _delete_new_agent(args: dict[str, Any], owner: Owner) -> None:
    # The same delete as the dashboard's, so the dream schedule `create` added goes too, not left firing nightly.
    agent = _owned_agent(args["agent_id"], owner)
    if agent:
        AgentService().delete(agent, owner.email)


@dataclass(kw_only=True)
class SaveAgent(Command):
    agent_id: str
    fields: dict[str, Any]

    establishes: ClassVar[bool] = True

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        current = _owned_agent(self.agent_id, ctx.owner)
        # A model change resets the reasoning effort, so undoing it has to put that back too
        kept = [*self.fields, "agent_reasoning_effort"]
        before = {key: getattr(current, key) for key in kept} if current else {}
        return Undo("restore_agent", {"agent_id": self.agent_id, "fields": before})

    def run(self, ctx: ApplyContext) -> None:
        ctx.applied[self.resource] = _applied(self.resource, _save_agent(self.agent_id, self.fields, ctx.owner))


def _save_agent(agent_id: str, fields: dict[str, Any], owner: Owner) -> Agent:
    current = _owned_agent(agent_id, owner)
    if current is None:
        raise RuntimeError("The agent was deleted since the plan. Plan again.")
    return AgentRepository().save(current.updated(fields))


@undo_action("restore_agent")
def _restore_agent(args: dict[str, Any], owner: Owner) -> None:
    if args["fields"]:
        _save_agent(args["agent_id"], args["fields"], owner)


@dataclass(kw_only=True)
class LinkKnowledgeBase(Command):
    knowledge_base: str

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        return Undo("unlink_knowledge_base", self._ids(ctx))

    def run(self, ctx: ApplyContext) -> None:
        ids = self._ids(ctx)
        AgentKnowledgeBaseRepository().link(ids["agent_id"], ids["kb_id"], ctx.owner.user_id)

    def _ids(self, ctx: ApplyContext) -> dict[str, str]:
        return {"agent_id": ctx.applied[self.resource].id, "kb_id": ctx.applied[self.knowledge_base].id}


@dataclass(kw_only=True)
class UnlinkKnowledgeBase(LinkKnowledgeBase):
    #: Found by the plan: what's taken away may not be in this version at all.
    kb_id: str

    def _ids(self, ctx: ApplyContext) -> dict[str, str]:
        return {"agent_id": ctx.applied[self.resource].id, "kb_id": self.kb_id}

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        return Undo("link_knowledge_base", self._ids(ctx))

    def run(self, ctx: ApplyContext) -> None:
        ids = self._ids(ctx)
        AgentKnowledgeBaseRepository().unlink(ids["agent_id"], ids["kb_id"])


@undo_action("unlink_knowledge_base")
def _unlink_knowledge_base(args: dict[str, Any], owner: Owner) -> None:
    AgentKnowledgeBaseRepository().unlink(args["agent_id"], args["kb_id"])


@undo_action("link_knowledge_base")
def _link_knowledge_base(args: dict[str, Any], owner: Owner) -> None:
    AgentKnowledgeBaseRepository().link(args["agent_id"], args["kb_id"], owner.user_id)


@dataclass(kw_only=True)
class EnableTools(Command):
    connection: str

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        return Undo("disable_tools", self._ids(ctx))

    def run(self, ctx: ApplyContext) -> None:
        _enable_tools(self._ids(ctx), ctx.owner)

    def _ids(self, ctx: ApplyContext) -> dict[str, str]:
        return {"agent_id": ctx.applied[self.resource].id, "mcp_id": ctx.applied[self.connection].id}


@dataclass(kw_only=True)
class DisableTools(EnableTools):
    #: Found by the plan: a connection the kit leaves out isn't in this version at all.
    mcp_id: str

    def _ids(self, ctx: ApplyContext) -> dict[str, str]:
        return {"agent_id": ctx.applied[self.resource].id, "mcp_id": self.mcp_id}

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        return Undo("enable_tools", self._ids(ctx))

    def run(self, ctx: ApplyContext) -> None:
        _disable_tools(self._ids(ctx), ctx.owner)


@undo_action("enable_tools")
def _enable_tools(args: dict[str, Any], owner: Owner) -> None:
    get_mcp_connector_service().enable_for_agent(account_id=owner.account_id, agent_id=args["agent_id"], mcp_id=args["mcp_id"])


@undo_action("disable_tools")
def _disable_tools(args: dict[str, Any], owner: Owner) -> None:
    get_mcp_connector_service().disable_for_agent(account_id=owner.account_id, agent_id=args["agent_id"], mcp_id=args["mcp_id"])


@dataclass(kw_only=True)
class InstallSkill(Command):
    entry: SkillEntry

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        config = skill_config(self.entry, _ids(ctx))
        return Undo("uninstall_skill", {
            "agent_id": ctx.applied[self.resource].id, "installed_skill_id": install_key(self.entry, config),
        })

    def run(self, ctx: ApplyContext) -> None:
        SkillService().install_skill(
            agent_id=ctx.applied[self.resource].id,
            skill_id=self.entry.id,
            owner=ctx.owner,
            raw_config=skill_config(self.entry, _ids(ctx)),
            enabled=self.entry.enabled,
            available_to=skill_audience(self.entry),
        )


@undo_action("uninstall_skill")
def _uninstall_skill(args: dict[str, Any], owner: Owner) -> None:
    SkillService().uninstall(agent_id=args["agent_id"], installed_skill_id=args["installed_skill_id"], owner=owner)


@dataclass(kw_only=True)
class UpdateSkill(Command):
    entry: SkillEntry
    installed_skill_id: str

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        agent_id = ctx.applied[self.resource].id
        current = AgentSkillRepository().find_by_id(agent_id, self.installed_skill_id)
        if current is None:
            return None
        return Undo("restore_skill", {
            "agent_id": agent_id,
            "installed_skill_id": self.installed_skill_id,
            # Plain settings only: secrets are stored apart, and the update keeps them.
            "enabled": current.enabled,
            "config": dict(current.config),
            "available_to": [ActorKind(kind).value for kind in current.available_to],
        })

    def run(self, ctx: ApplyContext) -> None:
        config = skill_config(self.entry, _ids(ctx))
        # Merges with the stored config, so secrets set on the Skills tab are kept.
        SkillService().update_installed(
            agent_id=ctx.applied[self.resource].id,
            installed_skill_id=self.installed_skill_id,
            owner=ctx.owner,
            enabled=self.entry.enabled,
            raw_config=config or None,
            available_to=[ActorKind.OWNER, *(skill_audience(self.entry) or [])],
        )


@undo_action("restore_skill")
def _restore_skill(args: dict[str, Any], owner: Owner) -> None:
    SkillService().update_installed(
        agent_id=args["agent_id"],
        installed_skill_id=args["installed_skill_id"],
        owner=owner,
        enabled=args["enabled"],
        raw_config=args["config"] or None,
        available_to=[ActorKind(kind) for kind in args["available_to"]],
    )


@dataclass(kw_only=True)
class UninstallSkill(Command):
    """Its settings and secrets go with it, so it can't be undone."""

    agent_id: str
    installed_skill_id: str

    reversibility: ClassVar[Reversibility] = Reversibility.IRREVERSIBLE

    def run(self, ctx: ApplyContext) -> None:
        SkillService().uninstall(
            agent_id=self.agent_id, installed_skill_id=self.installed_skill_id, owner=ctx.owner
        )


@dataclass(kw_only=True)
class SaveMemoryBlock(Command):
    """Adds a memory block to the owner's memory with the agent, or changes one. What it holds is kept."""

    block: MemoryBlockSpec

    def prepare(self, ctx: ApplyContext) -> Optional[Undo]:
        agent_id = ctx.applied[self.resource].id
        current = next((b for b in _memory_blocks(agent_id, ctx.owner) if b.block_name == self.block.name), None)
        return Undo("restore_memory_block", {
            "agent_id": agent_id, "name": self.block.name, "block": _memory_block_spec(current) if current else None,
        })

    def run(self, ctx: ApplyContext) -> None:
        _save_memory_block(ctx.applied[self.resource].id, self.block, ctx.owner)


def _save_memory_block(agent_id: str, block: MemoryBlockSpec, owner: Owner) -> None:
    repository = MemoryRepository()
    # The chat creates `human` and `persona` only for someone with no blocks at all, so a block added before the
    # owner's first chat would leave them without both
    repository.initialize_default_blocks(agent_id, owner.email)
    current = repository.get_block_definition(agent_id, owner.email, block.name)
    repository.save_block_definition(MemoryBlockDefinition(
        agent_id=agent_id,
        user_id=owner.email,
        block_name=block.name,
        description=block.description,
        word_limit=block.word_limit,
        **({"created_at": current.created_at} if current else {}),
    ))


@undo_action("restore_memory_block")
def _restore_memory_block(args: dict[str, Any], owner: Owner) -> None:
    """Puts the block back as it was, or takes off one that wasn't there. A block added and undone never held
    anything worth keeping: the apply was still running."""
    if args["block"] is None:
        MemoryRepository().delete_block_definition(args["agent_id"], owner.email, args["name"])
    else:
        _save_memory_block(args["agent_id"], MemoryBlockSpec.model_validate(args["block"]), owner)


@dataclass(kw_only=True)
class RemoveMemoryBlock(Command):
    """What the block holds goes with it, so it can't be undone."""

    agent_id: str
    block_name: str

    reversibility: ClassVar[Reversibility] = Reversibility.IRREVERSIBLE

    def run(self, ctx: ApplyContext) -> None:
        MemoryRepository().delete_block_definition(self.agent_id, ctx.owner.email, self.block_name)


@dataclass(kw_only=True)
class DeleteAgent(Command):
    agent_id: str

    reversibility: ClassVar[Reversibility] = Reversibility.IRREVERSIBLE
    deletes: ClassVar[bool] = True

    def run(self, ctx: ApplyContext) -> None:
        agent = _owned_agent(self.agent_id, ctx.owner)
        if agent:
            AgentService().delete(agent, ctx.owner.email)


def _ids(ctx: ApplyContext) -> dict[str, str]:
    return {name: resource.id for name, resource in ctx.applied.items()}


# --- The kind -----------------------------------------------------------------------------------------------


class AgentKind(ManagedKind[AgentSpec]):
    kind = "Agent"
    label = "Agent"
    use_when = "Anything people chat with: a support assistant, a docs helper, an agent with skills such as forms or email."
    deletes = "its conversations, skills, widget keys and API keys go with it"
    spec_model = AgentSpec
    exposes = ("id", "name")
    feeds = "chats through"
    dashboard_path = "/dashboard/agents/{id}"
    export_name = "agent"
    drafted_whole = True

    def linked(self, agent_id: str, owner: Owner) -> list[tuple[str, str, Any]]:
        """(kind, id, record) of every resource the agent links to, in link order."""
        found: list[tuple[str, str, Any]] = []
        for link in AgentKnowledgeBaseRepository().find_kbs_for_agent(agent_id):
            kb = owned_kb(link.kb_id, owner)
            if kb is not None and kb.status != KnowledgeBaseStatus.DELETED:
                found.append(("KnowledgeBase", kb.kb_id, kb))
        connections = get_mcp_connection_repository()
        for mcp_link in connections.list_agent_connections(agent_id):
            connection = connections.find_connection(owner.account_id, mcp_link.mcp_id) if mcp_link.enabled else None
            if connection is not None:
                found.append(("McpConnection", connection.mcp_id, connection))
        return found

    def existing(self, owner: Owner) -> list[Found]:
        return [_found(agent) for agent in AgentRepository().list_owned(owner.account_id, owner.user_id)]

    def read(self, owner: Owner, resource_id: str) -> Optional[Found]:
        agent = _owned_agent(resource_id, owner)
        if agent is None:
            return None
        links = {linked_id: kind for kind, linked_id, _ in self.linked(agent.agent_id, owner)}
        links.update({key.key_id: WidgetKeyKind.kind for key in WidgetKeyKind().for_agent(agent.agent_id)})
        return _found(agent, links)

    def observe(self, record: Agent, names: Mapping[str, str]) -> dict[str, Any]:
        """Skills a blueprint can't describe (ones that need a secret to install) are left out; applying never
        removes a skill, so they stay on the agent as they are."""
        resource: dict[str, Any] = {
            "kind": self.kind,
            "id": record.agent_id,
            "name": record.agent_name,
            "provider": record.agent_provider,
            "instructions": record.agent_persona,
            "session_timeout_minutes": record.session_timeout_minutes,
        }
        if record.agent_model:
            resource["model"] = record.agent_model
        if record.agent_description:
            resource["description"] = record.agent_description
        linked = self.linked(record.agent_id, owner_of(record))
        for field_name, kind in (("knowledge_bases", "KnowledgeBase"), ("mcp_connections", "McpConnection")):
            targets = [names[linked_id] for linked_kind, linked_id, _ in linked if linked_kind == kind and linked_id in names]
            if targets:
                resource[field_name] = targets
        skills = [entry for skill in AgentSkillRepository().list_by_agent(record.agent_id) if (entry := _skill_entry(skill))]
        if skills:
            resource["skills"] = skills
        memory_blocks = [_memory_block_spec(block) for block in _memory_blocks(record.agent_id, owner_of(record))]
        if memory_blocks:
            resource["memory_blocks"] = memory_blocks
        return resource

    def card_details(self, spec: AgentSpec) -> list[str]:
        details = [f"Thinks with {spec.provider}" + (f" · {spec.model}" if spec.model else "")]
        if spec.skills:
            variants = skill_variants()
            names = [variants[entry.id].skill.manifest.name if entry.id in variants else entry.id for entry in spec.skills]
            details.append("Skills: " + ", ".join(names))
        if spec.knowledge_bases:
            details.append(_count(len(spec.knowledge_bases), "Answers from {n} knowledge base"))
        if spec.mcp_connections:
            details.append(_count(len(spec.mcp_connections), "Uses tools from {n} connection"))
        if spec.memory_blocks:
            details.append("Remembers: " + ", ".join(block.name for block in spec.memory_blocks))
        return details

    def references(self, name: str, spec: AgentSpec) -> list[Reference]:
        """Its links, any skill setting that names another agent, and the lead forms its instructions name."""
        return [*super().references(name, spec), *skill_references(name, spec.skills), *_lead_form_references(name, spec)]

    def find_existing(self, name: str, spec: AgentSpec, ctx: PlanContext) -> Optional[Existing]:
        repo = AgentRepository()
        if spec.id:
            agent = _owned_agent(spec.id, ctx.owner, repo)
            if not agent:
                raise NotFound(f"There's no agent with id '{spec.id}' in your account.")
            return Existing(id=agent.agent_id, record=agent, matched_by="id")
        owner = ctx.owner
        agent = repo.find_by_name(owner.account_id, owner.user_id, spec.name)
        return Existing(id=agent.agent_id, record=agent, matched_by="name") if agent else None

    def applied(self, name: str, record: Agent) -> AppliedResource:
        return _applied(name, record)

    def reconcile(
        self, spec: AgentSpec, existing: Optional[Existing], before: Optional[dict[str, Any]], ctx: PlanContext
    ) -> Outcome:
        return reconcile(spec, existing.observed if existing else None, before, _reconcile_context(ctx))

    def commands(
        self, name: str, spec: AgentSpec, existing: Optional[Existing], outcome: Outcome, ctx: PlanContext
    ) -> list[Command]:
        """Adds what's missing and changes what differs. Takes away a link or skill only if the kit's last version
        declared it and this one leaves it out; ones the kit never declared stay as they are."""
        commands: list[Command] = [self._establish(name, spec, existing, outcome)]
        for item in outcome.items("added", "knowledge_bases"):
            commands.append(LinkKnowledgeBase(
                resource=name, uses=frozenset({item.now}), knowledge_base=item.now, says=(item.says,)
            ))
        for item in outcome.items("removed", "knowledge_bases"):
            commands.append(UnlinkKnowledgeBase(
                resource=name, knowledge_base=item.actual, kb_id=ctx.matched[item.actual].id, removal=item.says
            ))
        for item in outcome.items("added", "mcp_connections"):
            commands.append(EnableTools(resource=name, uses=frozenset({item.now}), connection=item.now, says=(item.says,)))
        for item in outcome.items("removed", "mcp_connections"):
            commands.append(DisableTools(
                resource=name, connection=item.actual, mcp_id=ctx.matched[item.actual].id, removal=item.says
            ))
        for item in outcome.items("added", "skills"):
            commands.append(InstallSkill(resource=name, uses=_skill_uses(name, item.now), entry=item.now, says=(item.says,)))
        for item in outcome.items("changed", "skills"):
            commands.append(UpdateSkill(
                resource=name, uses=_skill_uses(name, item.now), entry=item.now, installed_skill_id=item.key,
                says=(item.says,),
            ))
        for item in outcome.items("removed", "skills"):
            commands.append(UninstallSkill(
                resource=name, agent_id=existing.id if existing else "", installed_skill_id=item.key, removal=item.says
            ))
        for kind in ("added", "changed"):
            for item in outcome.items(kind, "memory_blocks"):
                commands.append(SaveMemoryBlock(resource=name, block=_memory_block(item.now), says=(item.says,)))
        for item in outcome.items("removed", "memory_blocks"):
            commands.append(RemoveMemoryBlock(
                resource=name, agent_id=existing.id if existing else "", block_name=item.key, removal=item.says
            ))
        return commands

    def _establish(self, name: str, spec: AgentSpec, existing: Optional[Existing], outcome: Outcome) -> Command:
        if existing is None:
            return CreateAgent(resource=name, request=CreateAgentRequest(
                agent_name=spec.name,
                agent_architecture=BLUEPRINT_ARCHITECTURE,
                agent_provider=spec.provider,
                agent_model=spec.model,
                agent_persona=spec.instructions,
                agent_description=spec.description,
                session_timeout_minutes=spec.session_timeout_minutes,
            ))
        fields = outcome.values(AgentSpec)
        if not fields:
            return Use(resource=name, applied=_applied(name, existing.record))
        return SaveAgent(resource=name, agent_id=existing.id, fields=fields, says=outcome.says())

    def delete_commands(self, name: str, spec: AgentSpec, existing: Existing, removal: str) -> list[Command]:
        uses = frozenset(ref.target for ref in self.references(name, spec))
        return [DeleteAgent(resource=name, uses=uses, agent_id=existing.id, removal=removal)]

    def check(self, name: str, spec: AgentSpec, change: Change, ctx: PlanContext) -> list[BlueprintIssue]:
        path = f"resources.{name}"
        issues: list[BlueprintIssue] = []
        if change.action == Action.UNCHANGED:
            return issues
        owner = ctx.owner
        same_name = AgentRepository().find_by_name(owner.account_id, owner.user_id, spec.name)
        if same_name and (change.existing is None or same_name.agent_id != change.existing.id):
            issues.append(BlueprintIssue(
                path=f"{path}.name",
                message=f"You already have another agent called '{spec.name}'.",
                hint="Choose a different name.",
            ))

        provider_ready = get_provider_settings_repository().find_by_provider(ctx.owner.account_id, spec.provider)
        try:
            validate_model_choice(ctx.owner, spec.provider, None)
        except ValueError:
            provider_ready = None
        if not provider_ready:
            issues.append(BlueprintIssue(
                path=f"{path}.provider",
                message=f"The provider '{spec.provider}' isn't set up on your account.",
                hint="An account admin can set it up in Settings > Provider Configuration, or choose one already set up.",
            ))
        elif spec.model:
            try:
                validate_model_choice(ctx.owner, spec.provider, spec.model)
            except ValueError:
                issues.append(BlueprintIssue(
                    path=f"{path}.model",
                    message=f"'{spec.model}' isn't a model {spec.provider} offers you.",
                    hint="Leave `model` out to use the provider's default.",
                ))

        issues += missing_lead_forms(
            macro_arguments(spec.instructions, "lead_form"), f"resources.{name}.instructions", ctx
        )

        ids = ctx.ids()
        installed = {_skill_key(entry, ids) for entry in (change.existing.observed.get("skills", []) if change.existing else [])}
        service = SkillService()
        for index, entry in enumerate(spec.skills):
            config = skill_config(entry, ids)
            if install_key(entry, config) in installed:
                continue
            try:
                service.check_install(
                    skill_id=entry.id,
                    owner=ctx.owner,
                    raw_config=config,
                    enabled=entry.enabled,
                    available_to=skill_audience(entry),
                    pending_fields=pending_agents(entry, config, ctx.created),
                )
            except ValueError as e:
                issues.append(BlueprintIssue(path=f"{path}.skills[{index}]", message=str(e)))
        return issues

    def usage(self, spec: AgentSpec, change: Change) -> Usage:
        return Usage(agents=1 if change.action == Action.CREATE else 0)

    def describe(self, name: str, spec: AgentSpec) -> str:
        parts = [f"Create agent '{spec.name}' on {spec.provider}"]
        if spec.knowledge_bases:
            parts.append(f"linked to {', '.join(spec.knowledge_bases)}")
        if spec.mcp_connections:
            parts.append(f"using the tools of {', '.join(spec.mcp_connections)}")
        if spec.skills:
            parts.append(f"with skills {', '.join(entry.id for entry in spec.skills)}")
        if spec.memory_blocks:
            parts.append(f"remembering in {', '.join(block.name for block in spec.memory_blocks)}")
        return ", ".join(parts)


def _lead_form_references(name: str, spec: AgentSpec) -> list[Reference]:
    """`{{ lead_form:<slug> }}` names the LeadForm resource of that slug, or a form already in the account."""
    return [
        Reference(
            path=f"resources.{name}.instructions",
            target=lead_form_resource(slug),
            kind="LeadForm",
            where="its instructions",
            may_be_id=True,
        )
        for slug in macro_arguments(spec.instructions, "lead_form")
    ]
