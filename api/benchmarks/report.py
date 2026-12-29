"""What a run says on its own, and what changed between two runs."""

from math import sqrt
from statistics import mean

from benchmarks.runner import Run, TrialResult

#: Standard normal deviate of a 95% interval
Z = 1.96


def summary(run: Run) -> str:
    rows = [["task", "passed", "model calls", "tool calls", "prompt tokens", "cached", "seconds"]]
    for task, trials in _by_task(run.trials).items():
        rows.append([
            task,
            f"{_passed(trials)}/{len(trials)}",
            f"{mean(t.model_calls for t in trials):.0f}",
            f"{mean(t.tool_calls for t in trials):.0f}",
            f"{mean(t.prompt_tokens for t in trials):,.0f}",
            _cached(trials),
            f"{mean(t.seconds for t in trials):.1f}",
        ])
    passed, total = _passed(run.trials), len(run.trials)
    low, high = wilson_interval(passed, total)
    failures = [f"  {t.task} #{t.trial}: {t.error or '; '.join(t.problems)}" for t in run.trials if not t.passed]
    return "\n".join([
        f"{run.label}: {run.provider} {run.model_under_test}, commit {run.commit}, suite v{run.suite_version}",
        "",
        _table(rows),
        "",
        f"Passed {passed} of {total}: {_percent(passed, total)} (95% interval {low:.0%} to {high:.0%})",
        f"Prompt tokens per passed trial: {_tokens_per_pass(run.trials)}",
        *(["", "Failures:", *failures] if failures else []),
    ])


def comparison(before: Run, after: Run) -> str:
    """Trial by trial: only (task, trial) pairs both runs have are counted, since they were given the same data."""
    if before.suite_version != after.suite_version:
        raise ValueError(
            f"Suite v{before.suite_version} and v{after.suite_version} score different tasks: rerun one of them"
        )
    shared = {(t.task, t.trial) for t in before.trials} & {(t.task, t.trial) for t in after.trials}
    if not shared:
        raise ValueError("The two runs have no trial in common")
    old = [t for t in before.trials if (t.task, t.trial) in shared]
    new = [t for t in after.trials if (t.task, t.trial) in shared]

    rows = [["task", "passed", "model calls", "tool calls", "prompt tokens", "seconds"]]
    new_by_task = _by_task(new)
    for task, was in _by_task(old).items():
        now = new_by_task[task]
        rows.append([
            task,
            f"{_passed(was)}/{len(was)} -> {_passed(now)}/{len(now)}",
            _change(mean(t.model_calls for t in was), mean(t.model_calls for t in now)),
            _change(mean(t.tool_calls for t in was), mean(t.tool_calls for t in now)),
            _change(mean(t.prompt_tokens for t in was), mean(t.prompt_tokens for t in now)),
            _change(mean(t.seconds for t in was), mean(t.seconds for t in now), decimals=1),
        ])

    difference, low, high = pass_rate_change(_passed(old), _passed(new), len(shared))
    verdict = "better" if low > 0 else "worse" if high < 0 else "no difference this run can tell from chance"
    lines = [
        f"{before.label} ({before.commit}) -> {after.label} ({after.commit})",
        *_warnings(before, after, dropped=len(before.trials) + len(after.trials) - 2 * len(shared)),
        "",
        _table(rows),
        "",
        f"Pass rate: {_percent(_passed(old), len(old))} -> {_percent(_passed(new), len(new))}, "
        f"{difference:+.0%} (95% interval {low:+.0%} to {high:+.0%}): {verdict}",
        f"Prompt tokens per passed trial: {_tokens_per_pass(old)} -> {_tokens_per_pass(new)}",
    ]
    return "\n".join(lines)


def wilson_interval(passed: int, total: int) -> tuple[float, float]:
    """Where the true pass rate plausibly lies. Stays sensible at 0% and 100% and with few trials."""
    rate = passed / total
    centre = rate + Z * Z / (2 * total)
    spread = Z * sqrt(rate * (1 - rate) / total + Z * Z / (4 * total * total))
    scale = 1 + Z * Z / total
    return max(0.0, (centre - spread) / scale), min(1.0, (centre + spread) / scale)


def pass_rate_change(passed_before: int, passed_after: int, total: int) -> tuple[float, float, float]:
    """(change, low, high) by Newcombe's method: the two Wilson intervals combined."""
    before, after = passed_before / total, passed_after / total
    before_low, before_high = wilson_interval(passed_before, total)
    after_low, after_high = wilson_interval(passed_after, total)
    change = after - before
    low = change - sqrt((after - after_low) ** 2 + (before_high - before) ** 2)
    high = change + sqrt((after_high - after) ** 2 + (before - before_low) ** 2)
    return change, low, high


def _warnings(before: Run, after: Run, *, dropped: int) -> list[str]:
    warnings = []
    if (before.provider, before.model_under_test) != (after.provider, after.model_under_test):
        warnings.append(
            f"Warning: different models ({before.model_under_test} and {after.model_under_test}), "
            "so this doesn't measure the code"
        )
    if dropped:
        warnings.append(f"Warning: left out {dropped} trials that only one of the runs has")
    return warnings


def _by_task(trials: list[TrialResult]) -> dict[str, list[TrialResult]]:
    grouped: dict[str, list[TrialResult]] = {}
    for trial in trials:
        grouped.setdefault(trial.task, []).append(trial)
    return grouped


def _passed(trials: list[TrialResult]) -> int:
    return sum(trial.passed for trial in trials)


def _percent(part: float, whole: float) -> str:
    return f"{part / whole:.0%}"


def _cached(trials: list[TrialResult]) -> str:
    prompt = sum(t.prompt_tokens for t in trials)
    return _percent(sum(t.cache_read_tokens for t in trials), prompt) if prompt else "-"


def _tokens_per_pass(trials: list[TrialResult]) -> str:
    """Counts what failed trials spent too: saving tokens by giving up is no saving."""
    passed = _passed(trials)
    return f"{sum(t.prompt_tokens for t in trials) / passed:,.0f}" if passed else "none passed"


def _change(before: float, after: float, *, decimals: int = 0) -> str:
    was, now = f"{before:,.{decimals}f}", f"{after:,.{decimals}f}"
    if was == now:
        return f"{now} ="
    relative = f" ({(after - before) / before:+.0%})" if before else ""
    return f"{was} -> {now}{relative}"


def _table(rows: list[list[str]]) -> str:
    widths = [max(len(row[column]) for row in rows) for column in range(len(rows[0]))]
    return "\n".join("  ".join(cell.ljust(width) for cell, width in zip(row, widths, strict=True)).rstrip() for row in rows)
