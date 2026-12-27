"""`uv run python -m benchmarks run --label <name>`, from `api/`. See benchmarks/README.md."""

import argparse
import os
import sys
from pathlib import Path

from benchmarks.client import ModelChoice
from benchmarks.runner import API_DIR, RESULTS_DIR, TrialResult, run_suite
from benchmarks.tasks import SUITE


def main() -> None:
    parser = argparse.ArgumentParser(prog="python -m benchmarks")
    commands = parser.add_subparsers(dest="command", required=True)

    run = commands.add_parser("run", help="run the suite and save the results")
    run.add_argument("--label", required=True, help="names the results file, e.g. before-compaction")
    run.add_argument("--code", type=Path, default=API_DIR, help="the `api` directory to test (default: this one)")
    run.add_argument("--task", action="append", choices=[task.name for task in SUITE], help="repeat to pick several")
    run.add_argument("--trials", type=int, default=1)
    run.add_argument("--timeout", type=float, default=600, help="seconds allowed for one turn")
    run.add_argument("--provider", help="Anthropic, OpenAIAPI, Gemini, Ollama...; without it the model is scripted")
    run.add_argument("--model")
    run.add_argument("--key-env", help="environment variable that holds the provider's API key")
    run.add_argument("--endpoint", help="the Ollama endpoint URL")

    args = parser.parse_args()
    tasks = [task for task in SUITE if not args.task or task.name in args.task]
    run_suite(
        label=args.label,
        tasks=tasks,
        trials=args.trials,
        path=RESULTS_DIR / f"{args.label}.json",
        model=_model_choice(args),
        code=args.code,
        timeout_seconds=args.timeout,
        on_trial=_print_trial,
    )


def _model_choice(args: argparse.Namespace) -> ModelChoice | None:
    if not args.provider:
        return None
    if not args.model:
        sys.exit("--provider needs --model")
    credentials: dict[str, str] = {}
    if args.key_env:
        if not os.environ.get(args.key_env):
            sys.exit(f"{args.key_env} is not set")
        credentials["api_key"] = os.environ[args.key_env]
    if args.endpoint:
        credentials["endpoint_url"] = args.endpoint
    return ModelChoice(args.provider, args.model, credentials)


def _print_trial(result: TrialResult) -> None:
    verdict = "pass" if result.passed else "FAIL"
    print(
        f"{verdict}  {result.task} #{result.trial}  {result.seconds}s  {result.model_calls} model calls  "
        f"{result.tool_calls} tool calls  {result.prompt_tokens} prompt tokens"
        + ("" if result.passed else f"  ({result.error or '; '.join(result.problems)})"),
        flush=True,
    )


if __name__ == "__main__":
    main()
