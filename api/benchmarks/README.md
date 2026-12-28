# Agent benchmark

Fixed tool tasks, run through the public API, scored on what the agent actually did. Use it to tell whether a change
to the runtime made long, many-step work better or worse.

Run everything from `api/`. Nothing needs Docker or AWS: the API under test keeps its data in memory.

```bash
uv run python -m benchmarks run --label smoke           # free: a scripted model plays each task's solution
uv run python -m benchmarks report smoke
uv run python -m benchmarks compare before after
```

A scripted run checks the runtime (tools reach the agent, results reach the model, the turn finishes) and shows how
much context each task carries. It says nothing about answer quality: that needs a real model.

## Real models

`--credential` names the provider's setting and the environment variable holding it. The key is read by the CLI and
is not written to the results.

```bash
uv run python -m benchmarks run --label before-claude --trials 5 \
  --provider Anthropic --model <model id> --credential api_key=ANTHROPIC_API_KEY

uv run python -m benchmarks run --label before-local --trials 5 \
  --provider Ollama --model <tag> --endpoint http://localhost:11434
```

On a ChatGPT subscription, through the Codex CLI's sign-in:

```bash
uv run python -m benchmarks run --label before-codex --trials 3 --codex-sign-in --model gpt-6-luna
```

Only the CLI's access token is used, so the benchmark can't renew it or sign you out. If it has expired, use `codex`
once. Runs count against the subscription's usage limits.

Providers that take a key work (`Anthropic`, `OpenAIAPI`, `Gemini`, `Grok`), as does Ollama. Bedrock doesn't: the
in-memory AWS would answer for it. These runs cost money; `--task chain-5 --trials 1` is the cheap way to try one.

**Anthropic:** the provider currently records no usage for a model call that asks for a tool, so its token and
model-call counts are far too low until that is fixed.

## Comparing versions of the code

Check the other version out beside this one and point `--code` at its `api` directory. The same harness drives both.

```bash
git worktree add --detach /tmp/bench-before <commit>
uv run python -m benchmarks run --label before --code /tmp/bench-before/api --trials 5 ...
uv run python -m benchmarks run --label after --trials 5 ...
uv run python -m benchmarks compare before after
git worktree remove /tmp/bench-before
```

The other version runs with this checkout's Python environment, so it must need the same dependencies.

## Tasks

| Task | What it stresses |
| --- | --- |
| `chain-5`, `chain-15`, `chain-40` | Dependent steps: each record names the next, so nothing can be skipped or run in parallel |
| `chain-15-flaky` | Retrying a tool that fails once |
| `chain-15-large-results` | About 8,000 characters of noise in every result |
| `chain-8-then-recall` | A second turn asking about an earlier tool result, which the history doesn't keep |
| `invoices-12`, `invoices-30` | An automation: check every item, act on the matches, leave the rest |

Trial `n` of a task gets the same data in every run, and runs are compared trial by trial.

To add a task, add it to `SUITE` in `tasks.py` with a reference solution. Changing a task's wording, data or scoring
means bumping `SUITE_VERSION`: results from different versions are not compared.

## Reading a comparison

A model doesn't behave the same way twice. The report calls a pass-rate change real only when its 95% interval
excludes zero. At around a 70% pass rate, `--trials 5` (40 trials) can only show changes of about 20 points, and
`--trials 10` about 14. Smaller improvements need more trials, or read them from the token and call columns.

Results are saved to `benchmarks/results/` (gitignored), with the server's log beside each.

## How it works

```mermaid
flowchart LR
    R["Runner"] -- "HTTP: sign up, create agent, send message" --> A["API under test<br/>(own process, in-memory DynamoDB)"]
    A -- "model calls" --> M["Real model, or the scripted one"]
    A -- "MCP" --> T["Fake tools<br/>(one world per trial)"]
    R -- "scores" --> T
```

Each trial signs up its own user, so no memory or usage carries over. Scores come from the fake tools' own state,
not from what the agent says it did. The one change made to the code under test is in `api_server.py`: it may
connect to tools on `127.0.0.1`, which production refuses.

Not here yet: replaying real conversations, and a judge for open-ended answers.
