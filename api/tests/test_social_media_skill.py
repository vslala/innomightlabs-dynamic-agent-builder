"""The social_media skill: list accounts, check a post, publish it to LinkedIn, and never post the same thing twice."""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone

import httpx
import pytest

from src.config import settings
from src.config.settings import SocialAppCredentials
from src.connectors.social import networks
from src.connectors.social.models import SocialAccount, SocialAccountStatus
from src.connectors.social.networks.linkedin import LinkedInNetwork, escape_commentary
from src.connectors.social.repository import SocialAccountRepository
from src.crypto import encrypt
from src.skills.registry import get_skill_registry
from src.skills.social_media import actions
from tests.mock_data import TEST_USER_EMAIL, account_for, user_id_for

ACCOUNT_ID = account_for(TEST_USER_EMAIL)
POST_URN = "urn:li:share:7000000000000000001"


class FakeLinkedInPosts:
    def __init__(self) -> None:
        self.status = 201
        self.requests: list[httpx.Request] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if self.status == 201:
            return httpx.Response(201, headers={"x-restli-id": POST_URN})
        return httpx.Response(self.status, json={"message": "nope"})

    def bodies(self) -> list[dict]:
        return [json.loads(request.content) for request in self.requests]


@pytest.fixture
def linkedin(monkeypatch) -> FakeLinkedInPosts:
    fake = FakeLinkedInPosts()
    monkeypatch.setattr(networks, "NETWORKS", (LinkedInNetwork(transport=httpx.MockTransport(fake)),))
    monkeypatch.setattr(settings, "social_apps", {"linked_in": SocialAppCredentials("id", "secret")})
    return fake


def connect(handle: str = "Ada Lovelace", *, external_id: str = "member-1", expires_in: timedelta = timedelta(days=30)) -> SocialAccount:
    return SocialAccountRepository().connect(SocialAccount(
        account_id=ACCOUNT_ID, network="linkedin", external_id=external_id, handle=handle, display_name=handle,
        encrypted_credentials=encrypt(json.dumps({"access_token": "li-secret-token", "person_urn": f"urn:li:person:{external_id}"})),
        token_expires_at=datetime.now(timezone.utc) + expires_in, connected_by=user_id_for(TEST_USER_EMAIL),
    ))


def context(**extra) -> dict:
    return {"account_id": ACCOUNT_ID, **extra}


def automation_context(run: str = "run-1", node: str = "post") -> dict:
    return context(orchestrator_type="automation", automation_run_id=run, automation_node_id=node)


async def publish(text: str = "Hello LinkedIn", ctx: dict | None = None, **arguments) -> dict:
    return await actions.publish({"text": text, **arguments}, {}, ctx or context())


def test_the_skill_is_in_the_catalog_with_its_five_actions():
    manifest = get_skill_registry().get("social_media").manifest
    assert [action.name for action in manifest.actions] == ["accounts", "check", "recent_posts", "analytics", "post_analytics", "publish"]
    assert manifest.owner_only


def test_linkedin_reserved_characters_are_escaped_so_the_post_is_not_cut_short():
    assert escape_commentary("Ship it (now) #win @team_a") == r"Ship it \(now\) \#win \@team\_a"


@pytest.mark.asyncio
async def test_accounts_lists_each_account_with_its_limit_and_no_credentials(dynamodb_table, linkedin):
    connect()
    result = await actions.accounts({}, {}, context())
    [account] = result["accounts"]
    assert account["network"] == "linkedin" and account["status"] == "active" and account["max_characters"] == 3000
    assert "li-secret-token" not in json.dumps(result)


@pytest.mark.asyncio
async def test_check_reports_a_text_that_is_too_long_and_an_expired_sign_in(dynamodb_table, linkedin):
    connect("Ada", external_id="a")
    connect("Grace", external_id="b", expires_in=timedelta(days=-1))
    result = await actions.check({"text": "x" * 3001}, {}, context())
    reasons = {target["handle"]: target["reason"] for target in result["targets"]}
    assert reasons == {"Ada": "text_too_long", "Grace": "needs_reconnect"}


@pytest.mark.asyncio
async def test_publish_posts_to_linkedin_and_returns_the_link(dynamodb_table, linkedin):
    connect()
    result = await publish("Launch (today)")
    assert result["status"] == "published"
    [target] = result["targets"]
    assert target["url"] == f"https://www.linkedin.com/feed/update/{POST_URN}"
    [body] = linkedin.bodies()
    assert body["author"] == "urn:li:person:member-1" and body["commentary"] == r"Launch \(today\)"
    assert linkedin.requests[0].headers["authorization"] == "Bearer li-secret-token"
    assert "li-secret-token" not in json.dumps(result)


@pytest.mark.asyncio
async def test_a_retried_automation_step_does_not_post_twice(dynamodb_table, linkedin):
    connect()
    first = await publish(ctx=automation_context())
    again = await publish(ctx=automation_context())
    assert len(linkedin.requests) == 1
    assert again["targets"] == first["targets"]


@pytest.mark.asyncio
async def test_two_automation_runs_each_post(dynamodb_table, linkedin):
    connect()
    await publish(ctx=automation_context("run-1"))
    await publish(ctx=automation_context("run-2"))
    assert len(linkedin.requests) == 2


@pytest.mark.asyncio
async def test_a_rejected_post_may_be_tried_again_by_the_retry(dynamodb_table, linkedin):
    connect()
    same_post = context(automation_run_id="r", automation_node_id="n")
    linkedin.status = 422
    failed = await publish(ctx=same_post)
    assert failed["status"] == "failed" and failed["targets"][0]["reason"] == "rejected"
    linkedin.status = 201
    retried = await publish(ctx=same_post)
    assert retried["status"] == "published"


@pytest.mark.asyncio
async def test_an_uncertain_post_is_never_sent_again(dynamodb_table, linkedin):
    connect()
    same_post = context(automation_run_id="r", automation_node_id="n")
    linkedin.status = 502
    first = await publish(ctx=same_post)
    linkedin.status = 201
    again = await publish(ctx=same_post)
    assert first["targets"][0]["status"] == again["targets"][0]["status"] == "uncertain"
    assert len(linkedin.requests) == 1


@pytest.mark.asyncio
async def test_a_refused_token_marks_the_account_as_needing_reconnect(dynamodb_table, linkedin):
    account = connect()
    linkedin.status = 401
    result = await publish()
    assert result["targets"][0]["reason"] == "auth"
    assert SocialAccountRepository().get(ACCOUNT_ID, account.social_account_id).status == SocialAccountStatus.NEEDS_RECONNECT


@pytest.mark.asyncio
async def test_an_automation_step_fails_when_nothing_was_posted(dynamodb_table, linkedin):
    connect()
    linkedin.status = 422
    with pytest.raises(RuntimeError, match="Nothing was posted"):
        await publish(ctx=automation_context())


@pytest.mark.asyncio
async def test_one_failed_account_does_not_stop_the_other(dynamodb_table, linkedin):
    connect("Ada", external_id="a")
    connect("Grace", external_id="b", expires_in=timedelta(days=-1))
    result = await publish()
    assert result["status"] == "partial"
    assert {target["handle"]: target["status"] for target in result["targets"]} == {"Ada": "published", "Grace": "skipped"}


@pytest.mark.asyncio
async def test_a_chosen_account_is_the_only_one_posted_to(dynamodb_table, linkedin):
    connect("Ada", external_id="a")
    grace = connect("Grace", external_id="b")
    await publish(accounts=[grace.social_account_id])
    assert [body["author"] for body in linkedin.bodies()] == ["urn:li:person:b"]


@pytest.mark.asyncio
async def test_publishing_with_nothing_connected_says_where_to_connect(dynamodb_table, linkedin):
    with pytest.raises(ValueError, match="Social tab"):
        await publish()


@pytest.mark.asyncio
async def test_an_unknown_network_or_account_is_an_error(dynamodb_table, linkedin):
    connect()
    with pytest.raises(ValueError, match="Unknown social network"):
        await publish(network="myspace")
    with pytest.raises(ValueError, match="No connected social account"):
        await publish(accounts=["nope"])


@pytest.mark.asyncio
async def test_the_consent_preview_shows_the_post_and_where_it_goes_or_why_not(dynamodb_table, linkedin):
    """The person approves this before `publish` runs (docs/LLD-action-consent.md)."""
    connect("Ada Lovelace")
    connect("Old Page", external_id="member-2", expires_in=timedelta(days=-1))

    preview = await actions.publish_preview({"text": "Hello LinkedIn", "overrides": {"linkedin": "Longer"}}, {}, context())

    text, targets, overrides = preview["blocks"]
    assert text == {"kind": "text", "label": "Post", "value": "Hello LinkedIn", "format": "plain", "argument": "text"}
    by_label = {target["label"]: target for target in targets["items"]}
    assert by_label["LinkedIn · Ada Lovelace"]["will_run"] is True
    assert by_label["LinkedIn · Old Page"]["will_run"] is False and by_label["LinkedIn · Old Page"]["reason"]
    assert overrides["items"] == [{"label": "linkedin", "value": "Longer", "argument": None}]
    assert linkedin.requests == []


def test_publish_asks_the_person_first_and_lets_them_edit_the_text():
    publish_action = get_skill_registry().get("social_media").manifest.find_action("publish")
    assert publish_action.consent is not None
    assert publish_action.consent.editable == ["text"] and publish_action.consent.preview == "actions:publish_preview"


@pytest.fixture
def facebook(monkeypatch):
    from src.connectors.social.networks.facebook_pages import FacebookPagesNetwork
    from tests.test_connectors_social_facebook_pages import FakeGraph

    fake = FakeGraph()
    monkeypatch.setattr(networks, "NETWORKS", (LinkedInNetwork(), FacebookPagesNetwork(transport=httpx.MockTransport(fake))))
    monkeypatch.setattr(settings, "social_apps", {"linked_in": SocialAppCredentials("id", "secret"),
                                                  "facebook_pages": SocialAppCredentials("meta-app", "meta-secret")})
    monkeypatch.setattr(settings, "social_meta_graph_version", "v26.0")
    return fake


def connect_page(account_id: str = ACCOUNT_ID) -> SocialAccount:
    return SocialAccountRepository().connect(SocialAccount(
        account_id=account_id, network="facebook_page", external_id="111", handle="Acme", display_name="Acme",
        encrypted_credentials=encrypt(json.dumps({"page_access_token": "page-token-111", "page_id": "111"})),
        grant_id="fb-user-1", connected_by=user_id_for(TEST_USER_EMAIL),
    ))


@pytest.mark.asyncio
async def test_accounts_say_which_ones_need_an_image_and_can_read_their_posts(dynamodb_table, facebook):
    connect()
    connect_page()
    described = {account["network"]: account for account in (await actions.accounts({}, {}, context()))["accounts"]}
    assert described["facebook_page"]["reads_posts"] is True and described["linkedin"]["reads_posts"] is False
    assert described["facebook_page"]["requires_image"] is False and described["facebook_page"]["max_images"] == 10


@pytest.mark.asyncio
async def test_recent_posts_reads_a_pages_posts_with_the_limit_clamped_and_the_text_capped(dynamodb_table, facebook, monkeypatch):
    page = connect_page()
    monkeypatch.setattr(actions, "RECENT_POST_TEXT_MAX", 3)

    result = await actions.recent_posts({"social_account_id": page.social_account_id, "limit": 500}, {}, context())

    assert result["supported"] is True
    assert [post["text"] for post in result["posts"]] == ["Sec", ""]
    assert result["posts"][0] == {"posted_at": "2026-11-02T09:30:00+00:00", "text": "Sec",
                                  "url": "https://www.facebook.com/111/posts/2", "media": "carousel"}
    assert facebook.calls("/111/posts")[0].url.params["limit"] == "25"
    assert "page-token" not in json.dumps(result)


@pytest.mark.asyncio
async def test_recent_posts_says_when_a_network_cannot_read_posts(dynamodb_table, facebook):
    member = connect()
    result = await actions.recent_posts({"social_account_id": member.social_account_id}, {}, context())
    assert result == {"supported": False, "posts": [], "reason": "LinkedIn doesn't let apps read posts"}


@pytest.mark.asyncio
async def test_recent_posts_reads_only_the_accounts_own_connections(dynamodb_table, facebook):
    elsewhere = connect_page(account_id="another-account")
    with pytest.raises(ValueError, match="No connected social account"):
        await actions.recent_posts({"social_account_id": elsewhere.social_account_id}, {}, context())


@pytest.mark.asyncio
async def test_a_sign_in_facebook_refuses_while_reading_asks_for_a_reconnect(dynamodb_table, facebook):
    page = connect_page()
    facebook.failures["/111/posts"] = httpx.Response(400, json={"error": {"code": 190, "message": "expired"}})

    with pytest.raises(ValueError, match="no longer accepts"):
        await actions.recent_posts({"social_account_id": page.social_account_id}, {}, context())
    assert SocialAccountRepository().get(ACCOUNT_ID, page.social_account_id).status == SocialAccountStatus.NEEDS_RECONNECT


@pytest.fixture
def linkedin_page(monkeypatch):
    from src.connectors.social.networks.linkedin_pages import LinkedInPagesNetwork
    from tests.test_connectors_social_linkedin_pages import FakeLinkedIn

    fake = FakeLinkedIn()
    monkeypatch.setattr(networks, "NETWORKS", (LinkedInNetwork(), LinkedInPagesNetwork(transport=httpx.MockTransport(fake))))
    monkeypatch.setattr(settings, "social_apps", {"linked_in": SocialAppCredentials("id", "secret"),
                                                  "linked_in_pages": SocialAppCredentials("pages-id", "pages-secret")})
    return fake


def connect_linkedin_page() -> SocialAccount:
    return SocialAccountRepository().connect(SocialAccount(
        account_id=ACCOUNT_ID, network="linkedin_page", external_id="111", handle="@acme", display_name="Acme",
        encrypted_credentials=encrypt(json.dumps(
            {"access_token": "page-token", "author_urn": "urn:li:organization:111", "role": "ADMINISTRATOR"})),
        connected_by=user_id_for(TEST_USER_EMAIL),
    ))


@pytest.mark.asyncio
async def test_analytics_reads_a_linkedin_pages_performance_with_the_window_clamped(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    described = {account["network"]: account for account in (await actions.accounts({}, {}, context()))["accounts"]}
    assert described["linkedin_page"]["reads_analytics"] is True

    result = await actions.analytics({"social_account_id": page.social_account_id, "days": 5000}, {}, context())

    assert result["supported"] is True and result["days"] == 365 and result["handle"] == "@acme"
    assert result["metrics"]["followers"] == 1234 and result["metrics"]["impressions"] == 150
    assert result["metrics"]["page_views"] == 40
    assert "page-token" not in json.dumps(result)


@pytest.mark.asyncio
async def test_analytics_says_when_a_network_cannot_read_it(dynamodb_table, linkedin_page):
    member = connect()
    result = await actions.analytics({"social_account_id": member.social_account_id}, {}, context())
    assert result == {"supported": False, "reason": "LinkedIn doesn't let apps read analytics"}


@pytest.mark.asyncio
async def test_analytics_a_refused_sign_in_asks_for_a_reconnect(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    linkedin_page.statistics_status = 401
    with pytest.raises(ValueError, match="no longer accepts"):
        await actions.analytics({"social_account_id": page.social_account_id}, {}, context())
    assert SocialAccountRepository().get(ACCOUNT_ID, page.social_account_id).status == SocialAccountStatus.NEEDS_RECONNECT


@pytest.mark.asyncio
async def test_analytics_rejects_a_days_that_is_not_a_number(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    with pytest.raises(ValueError, match="whole number"):
        await actions.analytics({"social_account_id": page.social_account_id, "days": "last week"}, {}, context())


@pytest.mark.asyncio
async def test_analytics_names_only_the_metrics_asked_for_and_lists_the_rest(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    result = await actions.analytics(
        {"social_account_id": page.social_account_id, "metrics": ["impressions", "clicks"]}, {}, context())

    assert result["metrics"] == {"impressions": 150, "clicks": 10}
    assert "page_views" in result["available"] and "daily" not in result


@pytest.mark.asyncio
async def test_analytics_daily_rows_carry_the_columns_once(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    result = await actions.analytics(
        {"social_account_id": page.social_account_id, "metrics": ["impressions"], "daily": True}, {}, context())

    assert result["daily"] == {"columns": ["date", "impressions"], "rows": [["2026-12-01", 100], ["2026-12-02", 50]]}
    assert result["trend"] == {} and "at least 5 days" in result["note"], "two days are too few for a trend"


@pytest.mark.asyncio
async def test_analytics_refuses_a_metric_the_account_did_not_report(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    with pytest.raises(ValueError, match="Not reported for this account: reach"):
        await actions.analytics({"social_account_id": page.social_account_id, "metrics": ["reach"]}, {}, context())


@pytest.mark.asyncio
async def test_post_analytics_ranks_the_posts_by_what_was_asked(dynamodb_table, linkedin_page):
    page = connect_linkedin_page()
    described = {account["network"]: account for account in (await actions.accounts({}, {}, context()))["accounts"]}
    assert described["linkedin_page"]["reads_post_analytics"] is True

    by_rate = await actions.post_analytics({"social_account_id": page.social_account_id}, {}, context())
    by_clicks = await actions.post_analytics({"social_account_id": page.social_account_id, "rank_by": "clicks"}, {}, context())

    assert by_rate["ranked_by"] == "engagement_rate"
    assert [post["url"].rsplit("/", 1)[1] for post in by_rate["posts"]] == ["urn:li:share:1", "urn:li:share:2"]
    assert by_rate["posts"][0]["metrics"]["likes"] == 8 and by_rate["posts"][0]["posted_at"].startswith("2025-")
    assert [post["metrics"]["clicks"] for post in by_clicks["posts"]] == [10, 1]
    with pytest.raises(ValueError, match="rank_by"):
        await actions.post_analytics({"social_account_id": page.social_account_id, "rank_by": "vibes"}, {}, context())


@pytest.mark.asyncio
async def test_post_analytics_says_when_a_network_cannot_read_it(dynamodb_table, linkedin_page):
    member = connect()
    result = await actions.post_analytics({"social_account_id": member.social_account_id}, {}, context())
    assert result["supported"] is False and result["posts"] == []


@pytest.mark.asyncio
async def test_post_analytics_keeps_only_posts_inside_the_window_and_says_whether_the_limit_cut_it_short(
        dynamodb_table, linkedin_page, monkeypatch):
    class Dec_1_2025(datetime):
        @classmethod
        def now(cls, tz=None):
            return datetime(2025, 12, 1, tzinfo=tz)

    monkeypatch.setattr(actions, "datetime", Dec_1_2025)
    page = connect_linkedin_page()
    arguments = {"social_account_id": page.social_account_id}

    # The fake page's posts went out on 2025-11-24 and 2025-11-12 (the first being 7 days before "now")
    week = await actions.post_analytics({**arguments, "days": 10}, {}, context())
    assert [post["url"].rsplit("/", 1)[1] for post in week["posts"]] == ["urn:li:share:1"]
    assert week["covers_window"] is True, "an older post was reached, so nothing in the window is missing"

    # Every post fetched is inside the window and the limit was 2: older ones may be past it
    capped = await actions.post_analytics({**arguments, "days": 365, "limit": 2}, {}, context())
    assert capped["covers_window"] is False
    assert "covers_window" not in await actions.post_analytics(arguments, {}, context())
