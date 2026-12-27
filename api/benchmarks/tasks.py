"""The tasks. Each builds the same data for the same trial number, so two runs can be compared trial by trial.

Every task also carries `solve`, a reference solution: it proves the task can be done with its tools, and drives the
scripted model that exercises the whole runtime without paying a real one.
"""

import json
import random
import re
from collections.abc import Callable, Generator
from dataclasses import dataclass
from typing import Any

from benchmarks.world import Tool, ToolError, World

#: Bump when a task's wording, data or scoring changes: results of different versions are not comparable
SUITE_VERSION = 1

FILLER_WORDS = "amber basin cedar delta ember fjord grove harbor inlet juniper kestrel lagoon meadow nectar".split()


@dataclass(frozen=True)
class Call:
    tool: str
    arguments: dict[str, Any]


@dataclass(frozen=True)
class Reply:
    text: str


#: Yields what to do next; is sent what the model was told by the tool it called (None after a reply)
Solution = Generator[Call | Reply, str | None, None]


@dataclass(frozen=True)
class Scenario:
    #: What the person says, one entry per turn of the same conversation
    turns: list[str]
    world: World
    #: What is wrong with the work, given the agent's reply to each turn. Empty means it passed.
    check: Callable[[list[str]], list[str]]
    solve: Callable[[], Solution]


@dataclass(frozen=True)
class Task:
    name: str
    build: Callable[[random.Random], Scenario]

    def scenario(self, trial: int) -> Scenario:
        return self.build(random.Random(f"{SUITE_VERSION}:{self.name}:{trial}"))


def tool_payload(result: str | None) -> dict[str, Any] | None:
    """The data in an MCP tool result as the model is shown it, or None when the tool failed."""
    envelope = json.loads(result or "{}")
    if envelope.get("isError") or not envelope.get("content"):
        return None
    payload: dict[str, Any] = json.loads(envelope["content"][0]["text"])
    return payload


def _fetch(tool: str, arguments: dict[str, Any]) -> Generator[Call, str | None, dict[str, Any]]:
    """Call until it succeeds: the flaky tasks fail a first attempt."""
    for _attempt in range(3):
        payload = tool_payload((yield Call(tool, arguments)))
        if payload is not None:
            return payload
    raise RuntimeError(f"{tool} kept failing with {arguments}")


def _parameters(**types: str) -> dict[str, Any]:
    return {
        "type": "object",
        "properties": {name: {"type": kind} for name, kind in types.items()},
        "required": list(types),
    }


def _mentions(reply: str, number: int) -> bool:
    return re.search(rf"(?<!\d){number}(?!\d)", reply.replace(",", "")) is not None


def _filler(rng: random.Random, chars: int) -> str:
    words: list[str] = []
    length = 0
    while length < chars:
        words.append(rng.choice(FILLER_WORDS))
        length += len(words[-1]) + 1
    return " ".join(words)


def chain(
    steps: int, *, flaky_every: int = 0, payload_chars: int = 0, recall: int = 0
) -> Callable[[random.Random], Scenario]:
    """Follow linked records one at a time and add them up: no step can start before the one before it.

    `recall` adds a second turn asking for that record's amount, which only the first turn's tool results held."""

    def build(rng: random.Random) -> Scenario:
        ids = [f"rec-{number}" for number in rng.sample(range(10_000_000, 99_999_999), steps)]
        amounts = rng.sample(range(10_000, 99_999), steps)
        records = {
            record_id: {
                "amount": amount,
                "next_record_id": next_id,
                **({"notes": _filler(rng, payload_chars)} if payload_chars else {}),
            }
            for record_id, amount, next_id in zip(ids, amounts, [*ids[1:], None], strict=True)
        }
        flaky = set(ids[flaky_every - 1 :: flaky_every]) if flaky_every else set()
        fetched: set[str] = set()
        submitted: list[int] = []
        total = sum(amounts)

        def get_record(record_id: str) -> dict[str, Any]:
            if record_id in flaky:
                flaky.discard(record_id)
                raise ToolError("The record store is temporarily unavailable. Try again.")
            if record_id not in records:
                raise ToolError(f"No record {record_id}")
            fetched.add(record_id)
            return records[record_id]

        def submit_total(total: int) -> dict[str, Any]:
            submitted.append(int(total))
            return {"accepted": True}

        def check(replies: list[str]) -> list[str]:
            problems = []
            if len(fetched) < len(ids):
                problems.append(f"read {len(fetched)} of {len(ids)} records")
            if not submitted:
                problems.append("never submitted a total")
            elif submitted[-1] != total:
                problems.append(f"submitted {submitted[-1]}, the total is {total}")
            if not _mentions(replies[0], total):
                problems.append("the reply doesn't give the total")
            if recall and not _mentions(replies[1], amounts[recall - 1]):
                problems.append(f"wrong amount for record {recall} of the chain")
            return problems

        def solve() -> Solution:
            found, record_id = 0, ids[0]
            while record_id:
                record = yield from _fetch("get_record", {"record_id": record_id})
                found += record["amount"]
                record_id = record["next_record_id"]
            yield Call("submit_total", {"total": found})
            yield Reply(f"The total is {found}.")
            if recall:
                yield Reply(f"It was {amounts[recall - 1]}.")

        world = World([
            Tool("get_record", "Read one record: its amount and the id of the next record.",
                 _parameters(record_id="string"), get_record),
            Tool("submit_total", "Submit the sum of all the amounts in the chain.",
                 _parameters(total="integer"), submit_total),
        ])
        prompt = (
            f"There is a chain of linked records that starts at record {ids[0]}. Each record has an amount and the id "
            "of the next record, until one has none. Add up the amounts of every record in the chain, submit the "
            "total with submit_total, then tell me the total."
        )
        question = f"What was the amount on record number {recall} of that chain, counting the first as 1?"
        return Scenario([prompt, question] if recall else [prompt], world, check, solve)

    return build


def flag_invoices(count: int) -> Callable[[random.Random], Scenario]:
    """An automation-shaped job: look at every item, act on the ones that match, leave the rest alone."""
    cutoff = "2026-06-01"
    page_size = 10

    def build(rng: random.Random) -> Scenario:
        invoices: dict[str, dict[str, Any]] = {
            f"inv-{number}": {
                "amount": rng.randrange(100, 5_000),
                "due_date": f"2026-{rng.randrange(1, 13):02d}-{rng.randrange(1, 29):02d}",
                "status": rng.choice(["paid", "unpaid"]),
            }
            for number in rng.sample(range(100_000, 999_999), count)
        }
        overdue = {key for key, row in invoices.items() if row["status"] == "unpaid" and row["due_date"] < cutoff}
        flagged: set[str] = set()

        def list_invoices(page: int) -> dict[str, Any]:
            ids = list(invoices)[(int(page) - 1) * page_size : int(page) * page_size]
            return {"invoice_ids": ids, "page": int(page), "total_pages": -(-count // page_size)}

        def get_invoice(invoice_id: str) -> dict[str, Any]:
            if invoice_id not in invoices:
                raise ToolError(f"No invoice {invoice_id}")
            return invoices[invoice_id]

        def flag_invoice(invoice_id: str) -> dict[str, Any]:
            get_invoice(invoice_id)
            flagged.add(invoice_id)
            return {"flagged": invoice_id}

        def check(replies: list[str]) -> list[str]:
            problems = []
            if missed := overdue - flagged:
                problems.append(f"missed {len(missed)} of {len(overdue)} overdue invoices")
            if extra := flagged - overdue:
                problems.append(f"flagged {len(extra)} invoices that aren't overdue")
            return problems

        def solve() -> Solution:
            page, pages = 1, 1
            to_flag = []
            while page <= pages:
                listing = yield from _fetch("list_invoices", {"page": page})
                pages = listing["total_pages"]
                for invoice_id in listing["invoice_ids"]:
                    row = yield from _fetch("get_invoice", {"invoice_id": invoice_id})
                    if row["status"] == "unpaid" and row["due_date"] < cutoff:
                        to_flag.append(invoice_id)
                page += 1
            for invoice_id in to_flag:
                yield Call("flag_invoice", {"invoice_id": invoice_id})
            yield Reply(f"Flagged {len(to_flag)} invoices.")

        world = World([
            Tool("list_invoices", "List invoice ids, ten to a page, starting at page 1.",
                 _parameters(page="integer"), list_invoices),
            Tool("get_invoice", "Read one invoice: amount, due date and whether it is paid.",
                 _parameters(invoice_id="string"), get_invoice),
            Tool("flag_invoice", "Flag an invoice for follow-up.", _parameters(invoice_id="string"), flag_invoice),
        ])
        prompt = (
            f"Go through every invoice and flag each one that is unpaid and was due before {cutoff}. "
            "Don't flag any other invoice. Tell me how many you flagged."
        )
        return Scenario([prompt], world, check, solve)

    return build


SUITE: list[Task] = [
    Task("chain-5", chain(5)),
    Task("chain-15", chain(15)),
    Task("chain-40", chain(40)),
    Task("chain-15-flaky", chain(15, flaky_every=4)),
    Task("chain-15-large-results", chain(15, payload_chars=8_000)),
    Task("chain-8-then-recall", chain(8, recall=3)),
    Task("invoices-12", flag_invoices(12)),
    Task("invoices-30", flag_invoices(30)),
]
