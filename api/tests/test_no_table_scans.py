"""A scan is billed for every item in the table, whatever its filter keeps. Five reapers scanning every five minutes
cost $47 a month on a 68 MB table. Query a key or a gsi2 partition instead (`src/common/work_queue.py`).
One-off scripts in `scripts/` may scan."""

import re
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "src"
SCAN = re.compile(r"""\.scan\(|get_paginator\(\s*["']scan["']""")


def test_the_application_never_scans_the_table():
    scans = [
        f"{path.relative_to(SOURCE)}:{number}"
        for path in SOURCE.rglob("*.py")
        for number, line in enumerate(path.read_text().splitlines(), start=1)
        if SCAN.search(line)
    ]

    assert scans == []
