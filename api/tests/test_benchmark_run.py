"""The benchmark's whole path: a real API process, its agent loop, the fake tools and the scripted model."""

import random
from dataclasses import replace

import pytest

from benchmarks.client import ModelChoice
from benchmarks.runner import Run, run_suite
from benchmarks.scripted_model import model_app
from benchmarks.serving import serve
from benchmarks.tasks import SUITE, Reply, Scenario, Solution, Task, chain


def _gives_up() -> Solution:
    yield Reply("I couldn't finish.")


def _lazy(rng: random.Random) -> Scenario:
    return replace(chain(3)(rng), solve=_gives_up)


def test_a_run_passes_good_work_fails_bad_work_and_saves_both(tmp_path):
    good = [task for task in SUITE if task.name in ("chain-5", "chain-8-then-recall")]
    path = tmp_path / "run.json"

    run_suite(label="test", tasks=[*good, Task("gives-up", _lazy)], trials=1, path=path)

    first, recall, lazy = Run.load(path).trials
    assert first.passed, first.error or first.problems
    assert (first.tool_calls, first.model_calls) == (6, 8)  # list the tools, 5 records, the total, the answer
    assert first.prompt_tokens > 0
    assert recall.passed, recall.error or recall.problems
    assert len(recall.replies) == 2
    assert not lazy.passed
    assert not lazy.error
    assert "never submitted a total" in lazy.problems


def test_a_model_that_cannot_be_set_up_ends_the_run_rather_than_failing_the_task(tmp_path):
    path = tmp_path / "run.json"

    with serve(model_app({})) as endpoint, pytest.raises(RuntimeError, match="isn't available"):
        missing = ModelChoice("Ollama", "missing", {"endpoint_url": f"{endpoint}/worlds/any"})
        run_suite(label="test", tasks=SUITE[:1], trials=1, path=path, model=missing)

    assert not path.exists()
