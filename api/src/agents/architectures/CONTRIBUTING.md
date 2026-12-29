# Contributing to Agent Architectures

This folder contains **agent architectures** (e.g. `krishna`) and the supporting plumbing that makes them maintainable at scale.

The goal of this document is to help you make changes **without turning a working architecture into a monolith**.

## Philosophy (read this first)

### 1) Keep architectures "waterfall"
There is one turn driver, `LoopArchitecture._drive` (`loop_architecture.py`): save the message, open the provider,
run the agentic loop, keep the reply. An architecture only loads what its turn needs (`_run_turn`) and returns a
`TurnPlan` (`_plan`): history, system prompt, how to render it again, tools and router.

If you find yourself adding branching logic or long blocks of formatting to the entrypoint, it probably belongs in a seam below.

### 2) Prefer typed state over cross-module "re-reads"
We aim for **one load per turn** for shared data (memory snapshot, enabled skills, KB ids, credentials). Then we render from that snapshot.

### 3) One responsibility per seam
Changes should be made at the appropriate seam. This reduces merge conflicts and keeps reasoning local.

### 4) A new architecture is a new way of running a turn
Agents that differ only in what they can do share one. `krishna-mini` and `krishna-memgpt` are both
`KrishnaArchitecture`; their feature flags are the `KrishnaProfile`s in `../krishna_profiles.py`. A tool category that
is off is neither loaded nor offered, so it cannot run (`krishna-mini` has only the document tools, offered once a file is attached; keep it that
way, the League report agent depends on reaching nothing). Something that runs differently (research, say) subclasses `AgentArchitecture`, or
`LoopArchitecture` if it uses the same loop.

### 5) Not every architecture is selectable
`krishna-mini` and `krishna-memgpt` are in `factory.py`, so agents can be created with them. `vishwakarma`
(Ila, the solution builder) is not: it runs one product workflow, and `src/builder/` creates it explicitly and
passes it to `start_turn(architecture=...)`. Its prompt lives in `prompt_templates/vishwakarma/` and its tools in
`src/builder/tools.py` (`ToolCategory.BUILDER`). See `docs/LLD-solution-blueprints.md`.

---

## The seams (where to make changes)

### A) Prompt & context building (preferred for most changes)
**Files:**
- `krishna_memgpt_prompt.py`
- `../../agents/prompt_templates/krishna_memgpt_system_prompt.j2`
- `../../agents/prompt_templates/krishna_memgpt/sections/*.j2`

**Use this seam when:**
- You want to add/remove/reorder system-prompt sections
- You want to change wording/instructions
- You want to add new context blocks (skills index, KB instructions, policy, diagnostics)

**How:**
1. Add or update a Jinja section template under `prompt_templates/krishna_memgpt/sections/`.
2. A section that comes with a set of tools belongs to their tool family: render it in a function in
   `krishna_memgpt_prompt.py` (`knowledge_base_section`) and set it as the family's `prompt_section`. Other sections
   are included from `krishna_memgpt_system_prompt.j2`, guarded by `{% if ... %}` when optional.
3. If the section needs new typed data, populate it once in the orchestrator and pass it through `build_krishna_memgpt_system_prompt`.

**Rule:** templates render already-loaded typed data. Avoid network calls, DB reads, and Python-side formatting helpers for prompt layout.

### B) Turn orchestration (keep it thin)
**Files:** `loop_architecture.py` (every turn), `krishna.py` (what a Krishna turn loads and offers)

**Use this seam when:**
- You need to change the order of turn steps (`loop_architecture.py`)
- You need to add a new preflight step to populate runtime state (`krishna.py`, behind the profile's flag)
- You need to change what the system prompt is built from (`krishna.py`, `_plan`)

**Rule:** don't copy the driver into an architecture. What varies goes into `TurnPlan`.

### C) Agentic loop mechanics
**File:** `../../agents/agentic_loop.py`

**Use this seam when:**
- You want to change how tool calls are batched
- You want to change how we append toolUse/toolResult blocks into context
- You want to change stop conditions or iteration limits

A turn moves through named steps (`Step`: ask the model, run tools, summarise, done, stopped). Only the driver in
`run_agentic_tool_loop` changes step, and what a model call leads to is the pure function `next_step_after_call`.
To change when the loop summarises or stops, change that function and its table test in `tests/test_agentic_loop.py`.

### D) Tool families, routing and tool error policy
**Files:** `krishna_memgpt_families.py`, `../../agents/tool_runtime/families.py`, `../../agents/tool_execution.py`

A turn offers the tool categories of its active families (`TOOL_FAMILIES`) that its profile has switched on, and
only those may run: the
`ToolExecutionRouter` is built with the same `offered` set. A family is active when the conversation holds a message
reference of a kind in its `triggered_by` (`messages/references.py`), or when its `when(state)` holds. Its
`prompt_section` is rendered only while it is active. Design: `docs/LLD-message-references-and-tool-families.md`.

**Use this seam when:**
- You add a new tool category: a `ToolCategory` (`../tool_categories.py`), its specs bound in
  `tool_runtime/factory.py`, one family entry, and the profiles that switch it on
- You want to standardize tool error outputs
- You want to change when a tool's outcome asks for a prompt refresh

### E) Per-turn runtime state
**File:** `../../agents/runtime_state.py`

**Use this seam when:**
- You need to add one more piece of state that multiple components need

---

## Robustness rules

### 1) Prompt refresh on memory mutation
If a tool mutates core memory, the model must not operate on stale memory.

- Declare it on the tool: `ToolSpec(mutates_prompt_context=True)`
- `tool_execution.py` reports it as `ToolExecutionOutcome.refresh_prompt` when the tool returns normally
- `agentic_loop.py` yields one `PromptRefreshNeeded` after a batch where any outcome asked for it
- `loop_architecture.py` replaces the system prompt with `TurnPlan.refresh_prompt()`

### 2) Error handling
- Tool failures should be returned as tool results (so the next loop iteration sees the failure).
- Fatal preflight failures should *not* call the LLM; they should return a clear SSE error to the UI.

---

## How to make a change (recommended procedure)

1. Create a branch from `main`
2. Make one small commit per step (plumbing → behavior → cleanup)
3. Run backend tests:
   ```bash
   cd api
   uv run pytest
   ```
4. In PR description, state:
   - which seam you changed
   - what new runtime fields/loaders were introduced
   - whether output formatting changed

---

## Common examples

### Example: add a new prompt section
1. Add `prompt_templates/krishna_memgpt/sections/my_section.j2`
2. Include it from `prompt_templates/krishna_memgpt_system_prompt.j2`
3. If it needs data, add a typed argument to `build_krishna_memgpt_system_prompt` and populate it once in `krishna.py`

### Example: tools that load when a message points at something
1. A reference kind: a class with `kind`, `attach`, `describe` and `recall_line`, registered with
   `messages.references.register` when its module is imported (`conversations/documents.py`)
2. A `ToolCategory` and its tools (native specs, or a core skill: `core: true` in a manifest)
3. A family: `ToolFamily(ToolCategory.X, triggered_by=frozenset({"x"}), prompt_section=...)` in `TOOL_FAMILIES`, and
   the category in the profiles that offer it (`../krishna_profiles.py`)
4. The client sends `references: [{kind, id}]` with the message

### Example: add a new tool that updates memory
1. Implement tool logic (native tool handler)
2. Declare its spec with `mutates_prompt_context=True` so the prompt is refreshed after it runs
3. Add/adjust tests

---

## Non-goals

- We are not trying to make everything generic immediately.
- We prefer incremental refactors with green tests over large rewrites.
