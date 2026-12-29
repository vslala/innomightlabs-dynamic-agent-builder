"""The report counts what both runs did on the same trials, and calls a change real only when it's beyond chance."""

import pytest

from benchmarks.report import comparison, pass_rate_change, summary, wilson_interval
from benchmarks.runner import Run, TrialResult


def _run(label: str, passes: list[bool], **changes) -> Run:
    trials = [
        TrialResult("chain-5", n, passed=ok, problems=[] if ok else ["wrong total"], model_calls=8, prompt_tokens=1_000)
        for n, ok in enumerate(passes)
    ]
    fields = {"suite_version": 1, "provider": "Anthropic", "model": "m", "commit": "abc", "started_at": "now"}
    return Run(label=label, trials=trials, **{**fields, **changes})


def test_a_summary_shows_pass_rate_failures_and_what_each_pass_cost():
    text = summary(_run("one", [True, False]))

    assert "Passed 1 of 2: 50%" in text
    assert "chain-5 #1: wrong total" in text
    assert "Prompt tokens per passed trial: 2,000" in text


@pytest.mark.parametrize(
    ("before", "after", "verdict"),
    [
        ([False] * 20, [True] * 20, "better"),
        ([True] * 20, [False] * 20, "worse"),
        ([True, False, True], [True, True, True], "no difference this run can tell from chance"),
    ],
)
def test_a_comparison_only_calls_a_change_real_beyond_chance(before, after, verdict):
    assert comparison(_run("a", before), _run("b", after)).splitlines()[-2].endswith(verdict)


def test_trials_in_only_one_run_are_left_out_and_reported():
    text = comparison(_run("a", [True, True, False]), _run("b", [True, True]))

    assert "left out 1 trials" in text
    assert "Pass rate: 100% -> 100%" in text


def test_a_different_model_is_pointed_out():
    assert "different models" in comparison(_run("a", [True]), _run("b", [True], model="other"))


def test_different_versions_of_the_suite_are_not_compared():
    with pytest.raises(ValueError, match="rerun one of them"):
        comparison(_run("a", [True]), _run("b", [True], suite_version=2))


def test_intervals_stay_within_bounds_at_the_extremes():
    assert wilson_interval(0, 5)[0] == 0
    assert wilson_interval(5, 5)[1] == 1
    change, low, high = pass_rate_change(5, 5, 5)
    assert low < change == 0 < high


def test_the_same_model_at_another_reasoning_effort_is_pointed_out():
    before, after = _run("before", [True]), _run("after", [True], reasoning_effort="high")

    assert "at high effort" in summary(after)
    assert "different models" in comparison(before, after)
