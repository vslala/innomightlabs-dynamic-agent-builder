from datetime import date, timedelta

import pytest

from src.connectors.social.networks.base import AccountAnalytics, DailyMetrics
from src.skills.social_media.analytics_view import shape


def series(impressions: list[int | None], clicks: list[int] | None = None) -> AccountAnalytics:
    """Days ending 2026-12-0N, oldest first; the last one is the newest (still being counted)."""
    start = date(2026, 12, 1)
    days = []
    for index, value in enumerate(impressions):
        values: dict[str, int | float] = {}
        if value is not None:
            values["impressions"] = value
        if clicks is not None:
            values["clicks"] = clicks[index]
            if value:
                values["engagement_rate"] = round(clicks[index] / value, 4)
        days.append(DailyMetrics(start + timedelta(days=index), values))
    return AccountAnalytics(days=len(days), impressions=sum(v or 0 for v in impressions), daily=tuple(days))


def test_the_trend_compares_the_two_halves_and_leaves_out_the_newest_day():
    # Complete days 10, 10, 30, 30; the newest day (0, not counted yet) must not drag the second half down
    shaped = shape(series([10, 10, 30, 30, 0]), ["impressions"], daily=True)

    assert shaped["trend"] == {"impressions": {"earlier": 20, "later": 60, "change_pct": 200}}
    assert "newest day" in shaped["note"]


def test_an_odd_number_of_complete_days_drops_the_middle_one():
    shaped = shape(series([10, 10, 99, 30, 30, 0]), ["impressions"], daily=True)

    assert shaped["trend"]["impressions"] == {"earlier": 20, "later": 60, "change_pct": 200}


def test_a_short_window_has_rows_but_no_trend():
    shaped = shape(series([10, 20, 30]), None, daily=True)

    assert shaped["trend"] == {} and "at least 5 days" in shaped["note"]
    assert shaped["daily"]["rows"][0] == ["2026-12-01", 10]


def test_the_engagement_rate_trend_is_weighted_by_each_days_impressions():
    # Earlier: 1 click on 100 impressions and 9 on 100 -> 0.05. Later: 30 on 100 and 0 on 100 -> 0.15
    shaped = shape(series([100, 100, 100, 100, 5], clicks=[1, 9, 30, 0, 0]), ["engagement_rate"], daily=True)

    assert shaped["trend"]["engagement_rate"] == {"earlier": 0.05, "later": 0.15, "change_pct": 200}


def test_a_metric_with_nothing_in_a_half_has_no_trend_and_a_zero_start_has_no_percentage():
    shaped = shape(series([0, 0, 40, 40, 1]), ["impressions"], daily=True)

    assert shaped["trend"]["impressions"] == {"earlier": 0, "later": 80, "change_pct": None}
    assert shape(series([None, None, None, None, None]), None, daily=True)["trend"] == {}


def test_only_the_asked_metrics_appear_in_the_rows_and_unknown_ones_are_refused():
    shaped = shape(series([1, 2, 3, 4, 5], clicks=[1, 1, 1, 1, 1]), ["clicks"], daily=True)

    assert shaped["daily"]["columns"] == ["date", "clicks"] and shaped["metrics"] == {}
    assert shaped["available"] == ["impressions", "clicks", "engagement_rate"]
    with pytest.raises(ValueError, match="Not reported for this account: reach. Available: impressions"):
        shape(series([1]), ["reach"], daily=False)
