"""Run tasks against a version of the API and save what happened, trial by trial."""

import json
import os
import secrets
import subprocess
import sys
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from pathlib import Path

import httpx

from benchmarks.client import ModelChoice, TrialClient, Usage
from benchmarks.mcp_server import mcp_app
from benchmarks.scripted_model import MODEL_NAME, ScriptedModel, model_app
from benchmarks.serving import LOOPBACK, free_port, serve
from benchmarks.tasks import SUITE_VERSION, Task
from benchmarks.world import World

API_DIR = Path(__file__).resolve().parents[1]
RESULTS_DIR = Path(__file__).resolve().parent / "results"
STARTUP_SECONDS = 60


@dataclass
class TrialResult:
    task: str
    trial: int
    passed: bool = False
    problems: list[str] = field(default_factory=list)
    #: Why the trial didn't finish, if it didn't
    error: str = ""
    seconds: float = 0
    tool_calls: int = 0
    failed_tool_calls: int = 0
    model_calls: int = 0
    prompt_tokens: int = 0
    completion_tokens: int = 0
    cache_read_tokens: int = 0
    replies: list[str] = field(default_factory=list)


@dataclass
class Run:
    label: str
    suite_version: int
    provider: str
    model: str
    commit: str
    started_at: str
    trials: list[TrialResult] = field(default_factory=list)
    #: Empty: the model's own default
    reasoning_effort: str = ""

    @property
    def model_under_test(self) -> str:
        return f"{self.model} at {self.reasoning_effort} effort" if self.reasoning_effort else self.model

    def save(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(asdict(self), indent=1))

    @classmethod
    def load(cls, path: Path) -> "Run":
        data = json.loads(path.read_text())
        return cls(**{**data, "trials": [TrialResult(**trial) for trial in data["trials"]]})


def run_suite(
    *,
    label: str,
    tasks: list[Task],
    trials: int,
    path: Path,
    model: ModelChoice | None = None,
    code: Path = API_DIR,
    timeout_seconds: float = 600,
    on_trial: Callable[[TrialResult], None] = lambda result: None,
) -> Run:
    """Without a `model`, the scripted one plays each task's reference solution. Saved after every trial."""
    run = Run(
        label=label,
        suite_version=SUITE_VERSION,
        provider=model.provider if model else "scripted",
        model=model.model if model else MODEL_NAME,
        commit=_commit(code),
        started_at=datetime.now(timezone.utc).isoformat(timespec="seconds"),
        reasoning_effort=(model.reasoning_effort or "") if model else "",
    )
    worlds: dict[str, World] = {}
    scripted: dict[str, ScriptedModel] = {}
    with serve(mcp_app(worlds)) as tools_url, serve(model_app(scripted)) as model_url:
        with api_under_test(code, path.with_suffix(".server.log")) as api_url:
            for task in tasks:
                for trial in range(trials):
                    key = secrets.token_hex(8)
                    scenario = task.scenario(trial)
                    worlds[key] = scenario.world
                    chosen = model
                    if chosen is None:
                        scripted[key] = ScriptedModel(scenario.solve)
                        chosen = ModelChoice("Ollama", MODEL_NAME, {"endpoint_url": f"{model_url}/worlds/{key}"})

                    result = TrialResult(task.name, trial)
                    # A set-up that fails (a wrong model or key) ends the run: it is not the agent failing the task
                    client = TrialClient.set_up(api_url, chosen, f"{tools_url}/worlds/{key}/mcp")
                    started = time.monotonic()
                    try:
                        for message in scenario.turns:
                            outcome = client.say(message, timeout_seconds)
                            result.replies.append(outcome.reply)
                            if outcome.errors:
                                raise RuntimeError("; ".join(outcome.errors))
                        result.problems = scenario.check(result.replies)
                    except (RuntimeError, TimeoutError, httpx.HTTPError) as error:
                        result.error = str(error)
                    result.seconds = round(time.monotonic() - started, 2)
                    result.passed = not result.error and not result.problems
                    result.tool_calls = len(scenario.world.calls)
                    result.failed_tool_calls = sum(call.failed for call in scenario.world.calls)
                    _add_usage(result, client)

                    run.trials.append(result)
                    run.save(path)
                    on_trial(result)
    return run


def _add_usage(result: TrialResult, client: TrialClient) -> None:
    try:
        usage = client.usage()
    except httpx.HTTPError:
        usage = Usage()
    finally:
        client.close()
    result.model_calls = usage.model_calls
    result.prompt_tokens = usage.prompt_tokens
    result.completion_tokens = usage.completion_tokens
    result.cache_read_tokens = usage.cache_read_tokens


@contextmanager
def api_under_test(code: Path, log_path: Path) -> Iterator[str]:
    """The API from `code` in its own process. It is given only what it needs, never the caller's environment,
    so credentials and service addresses loaded in this shell can't leak into a benchmark."""
    port = free_port()
    env = {
        "PATH": os.environ["PATH"],
        "HOME": os.environ["HOME"],
        "ENVIRONMENT": "dev",
        "AWS_REGION_NAME": "us-east-1",
        "AWS_DEFAULT_REGION": "us-east-1",
        "DYNAMODB_TABLE": "agent-benchmark",
        "JWT_SECRET": secrets.token_hex(32),
        "SCHEDULER_RUNTIME_ENABLED": "false",
        # The loop logs each model call (stop reason, tool calls, reasoning, tokens): what explains a failed trial
        "LOG_LEVEL": "INFO",
    }
    command = [sys.executable, str(API_DIR / "benchmarks" / "api_server.py"), "--code", str(code), "--port", str(port)]
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open("w") as log:
        process = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT)
        try:
            url = f"http://{LOOPBACK}:{port}"
            _wait_until_healthy(url, process, log_path)
            yield url
        finally:
            process.terminate()
            process.wait(timeout=20)


def _wait_until_healthy(url: str, process: "subprocess.Popen[bytes]", log_path: Path) -> None:
    deadline = time.monotonic() + STARTUP_SECONDS
    while time.monotonic() < deadline and process.poll() is None:
        try:
            if httpx.get(f"{url}/health", timeout=2).is_success:
                return
        except httpx.HTTPError:
            time.sleep(0.2)
    raise RuntimeError(f"The API did not start:\n{log_path.read_text()[-3000:]}")


def _commit(code: Path) -> str:
    """The commit under test, marked `-dirty` when its `api` directory has uncommitted changes."""

    def git(*args: str) -> str:
        return subprocess.run(["git", "-C", str(code), *args], capture_output=True, text=True).stdout.strip()

    head = git("rev-parse", "--short", "HEAD") or "unknown"
    return f"{head}-dirty" if git("status", "--porcelain", "--", ".") else head
