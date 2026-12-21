"""What the `analytics` action hands the agent: only the metrics it asked for, the days as compact rows, and a trend
worked out here, so the agent doesn't read a table and do the arithmetic itself."""

from __future__ import annotations

from dataclasses import fields
from typing import Any

from src.connectors.social.networks.base import AccountAnalytics

#: Shortest window with a trend: four complete days, so each half has two (the newest day is left out)
TREND_MIN_DAYS = 5

TREND_NOTE = ("Trend compares the first half of the days with the second half, leaving out the newest day: the "
              "network is still counting it.")
SHORT_NOTE = f"A trend needs a window of at least {TREND_MIN_DAYS} days."


def metric_names(result: AccountAnalytics) -> list[str]:
    """Every metric the network reported, in the order the result declares them."""
    seen = {name for name in result.reported()} | {name for day in result.daily for name in day.values}
    order = [field.name for field in fields(result) if field.name not in ("days", "daily")]
    return [name for name in order if name in seen]


def shape(result: AccountAnalytics, metrics: list[str] | None, daily: bool) -> dict[str, Any]:
    """Totals for the metrics asked for (all reported ones when none are named), `available` for what else exists,
    and with `daily`: rows by day plus the trend."""
    available = metric_names(result)
    unknown = [name for name in metrics or [] if name not in available]
    if unknown:
        raise ValueError(f"Not reported for this account: {', '.join(unknown)}. Available: {', '.join(available)}.")
    wanted = [name for name in available if not metrics or name in metrics]
    shaped: dict[str, Any] = {
        "metrics": {name: value for name, value in result.reported().items() if name in wanted},
        "available": available,
    }
    if not daily:
        return shaped
    columns = [name for name in wanted if any(name in day.values for day in result.daily)]
    shaped["daily"] = {"columns": ["date", *columns],
                       "rows": [[day.day.isoformat(), *(day.values.get(name) for name in columns)] for day in result.daily]}
    trend = _trend(result, columns)
    shaped["trend"] = trend
    shaped["note"] = TREND_NOTE if trend else SHORT_NOTE
    return shaped


def _trend(result: AccountAnalytics, columns: list[str]) -> dict[str, dict[str, float | int | None]]:
    complete = result.daily[:-1]
    if len(complete) < TREND_MIN_DAYS - 1:
        return {}
    half = len(complete) // 2
    earlier, later = complete[:half], complete[len(complete) - half:]
    trend: dict[str, dict[str, float | int | None]] = {}
    for name in columns:
        before, after = _level(earlier, name), _level(later, name)
        if before is None or after is None:
            continue
        trend[name] = {"earlier": before, "later": after,
                       "change_pct": round((after - before) / before * 100) if before else None}
    return trend


def _level(days: tuple[Any, ...] | list[Any], name: str) -> float | int | None:
    """A half's figure: the sum of a count, or for the engagement rate its average weighted by each day's impressions
    (the same as engagements over impressions). None when the half has nothing reported for it."""
    if name == "engagement_rate":
        pairs = [(day.values["engagement_rate"], day.values["impressions"]) for day in days
                 if "engagement_rate" in day.values and day.values.get("impressions")]
        weight = sum(impressions for _, impressions in pairs)
        return round(sum(rate * impressions for rate, impressions in pairs) / weight, 4) if weight else None
    values = [day.values[name] for day in days if name in day.values]
    return sum(values) if values else None
