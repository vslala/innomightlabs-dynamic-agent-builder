"""`uv run python -m benchmarks run|report|compare`, from `api/`. See benchmarks/README.md."""

import argparse
import os
import sys
from pathlib import Path

from benchmarks.client import ModelChoice
from benchmarks.codex import codex_sign_in
from benchmarks.report import comparison, summary
from benchmarks.runner import API_DIR, RESULTS_DIR, Run, TrialResult, run_suite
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
    run.add_argument("--reasoning-effort", help="one the model offers, e.g. high; the default is the model's own")
    run.add_argument(
        "--credential", action="append", default=[], metavar="FIELD=ENV_VAR",
        help="a provider setting read from the environment, e.g. api_key=ANTHROPIC_API_KEY",
    )
    run.add_argument("--endpoint", help="the Ollama endpoint URL")
    run.add_argument("--codex-sign-in", action="store_true", help="use the Codex CLI's ChatGPT sign-in")
    run.add_argument("--overwrite", action="store_true", help="replace a saved run of the same label")

    report = commands.add_parser("report", help="summarise a saved run")
    report.add_argument("label")
    compare = commands.add_parser("compare", help="what changed between two saved runs")
    compare.add_argument("before")
    compare.add_argument("after")

    args = parser.parse_args()
    if args.command == "report":
        print(summary(_saved(args.label)))
    elif args.command == "compare":
        try:
            print(comparison(_saved(args.before), _saved(args.after)))
        except ValueError as error:
            sys.exit(str(error))
    else:
        _run(args)


def _run(args: argparse.Namespace) -> None:
    path = RESULTS_DIR / f"{args.label}.json"
    if path.exists() and not args.overwrite:
        sys.exit(f"{path} exists. A real-model run costs money: pick another --label, or pass --overwrite.")
    try:
        finished = run_suite(
            label=args.label,
            tasks=[task for task in SUITE if not args.task or task.name in args.task],
            trials=args.trials,
            path=path,
            model=_model_choice(args),
            code=args.code,
            timeout_seconds=args.timeout,
            on_trial=_print_trial,
        )
    except RuntimeError as error:
        sys.exit(str(error))
    print(f"\n{summary(finished)}")


def _saved(label: str) -> Run:
    path = RESULTS_DIR / f"{label}.json"
    if not path.exists():
        sys.exit(f"No saved run called {label}")
    return Run.load(path)


def _model_choice(args: argparse.Namespace) -> ModelChoice | None:
    if args.codex_sign_in:
        if args.provider or not args.model:
            sys.exit("--codex-sign-in needs --model and no --provider")
        try:
            return ModelChoice(
                "OpenAI", args.model, codex_sign_in(), signed_in=True, reasoning_effort=args.reasoning_effort
            )
        except RuntimeError as error:
            sys.exit(str(error))
    if not args.provider:
        if args.reasoning_effort:
            sys.exit("--reasoning-effort needs a real model")
        return None
    if not args.model:
        sys.exit("--provider needs --model")
    credentials: dict[str, str] = {}
    for pair in args.credential:
        name, _, variable = pair.partition("=")
        if not os.environ.get(variable):
            sys.exit(f"--credential takes FIELD=ENV_VAR; the variable {variable!r} is not set")
        credentials[name] = os.environ[variable]
    if args.endpoint:
        credentials["endpoint_url"] = args.endpoint
    return ModelChoice(args.provider, args.model, credentials, reasoning_effort=args.reasoning_effort)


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
