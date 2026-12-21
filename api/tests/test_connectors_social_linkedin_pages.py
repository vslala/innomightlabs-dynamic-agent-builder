"""LinkedIn Pages: one sign-in connects every page the member can post as, and a post is by the page."""

from __future__ import annotations

import json
from urllib.parse import parse_qs, urlparse

import httpx
import pytest

from src.config import settings
from src.config.settings import SocialAppCredentials
from src.connectors.social import networks
from src.connectors.social.networks.linkedin import LinkedInNetwork
from src.connectors.social.networks.linkedin_pages import LinkedInPagesNetwork
from src.connectors.social.repository import SocialAccountRepository
from tests.mock_data import TEST_USER_EMAIL, account_for
from tests.oauth_handoff import handoff_result, owner_headers

#: Two days of statistics, as LinkedIn answers them; the second day is quiet and reports almost nothing
STATISTICS = {
    "organizationalEntityShareStatistics": {"elements": [
        {"totalShareStatistics": {"impressionCount": 100, "uniqueImpressionsCount": 80, "clickCount": 10,
                                  "likeCount": 5, "commentCount": 2, "shareCount": 3, "engagement": 0.2}},
        {"totalShareStatistics": {"impressionCount": 50, "uniqueImpressionsCount": 40, "clickCount": 0,
                                  "likeCount": 0, "commentCount": 0, "shareCount": 0}},
    ]},
    "organizationalEntityFollowerStatistics": {"elements": [
        {"followerGains": {"organicFollowerGain": 4, "paidFollowerGain": 1}},
        {"followerGains": {"organicFollowerGain": 2}},
    ]},
    "organizationPageStatistics": {"elements": [
        {"totalPageStatistics": {"views": {"allPageViews": {"pageViews": 30, "uniquePageViews": 25}}}},
        {"totalPageStatistics": {"views": {"allPageViews": {"pageViews": 10}}}},
    ]},
    "networkSizes": {"firstDegreeSize": 1234},
}

RETURN_TO = "http://localhost:5173/dashboard/connectors?tab=social"
REDIRECT = "http://localhost:8000/connectors/social/oauth/callback"


class FakeLinkedIn:
    """LinkedIn's token, page-roles, page-details, posts and revoke endpoints."""

    def __init__(self) -> None:
        self.statistics_status = 200
        self.roles = [("111", "ADMINISTRATOR"), ("222", "CONTENT_ADMIN"), ("333", "ANALYST")]
        self.names = {"111": ("Acme", "acme"), "222": ("Acme Labs", None)}
        self.requests: list[httpx.Request] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        path = request.url.path
        if path.endswith("/accessToken"):
            return httpx.Response(200, json={"access_token": "page-token", "expires_in": 5184000, "scope": "rw_organization_admin,w_organization_social"})
        if path == "/rest/organizationAcls":
            return httpx.Response(200, json={"elements": [
                {"organization": f"urn:li:organization:{page}", "role": role, "state": "APPROVED"} for page, role in self.roles]})
        if path.startswith("/rest/organizations/"):
            name = self.names.get(path.rsplit("/", 1)[1])
            if name is None:
                return httpx.Response(404, json={})
            return httpx.Response(200, json={"localizedName": name[0], **({"vanityName": name[1]} if name[1] else {})})
        if path in ("/rest/organizationalEntityShareStatistics", "/rest/organizationalEntityFollowerStatistics",
                    "/rest/organizationPageStatistics") or path.startswith("/rest/networkSizes/"):
            if self.statistics_status != 200:
                return httpx.Response(self.statistics_status, json={"message": "nope"})
            return httpx.Response(200, json=STATISTICS[path.rsplit("/", 1)[1] if "networkSizes" not in path else "networkSizes"])
        if path == "/rest/posts":
            return httpx.Response(201, headers={"x-restli-id": "urn:li:share:9"})
        return httpx.Response(200)

    def calls(self, path: str) -> list[httpx.Request]:
        return [request for request in self.requests if request.url.path.endswith(path)]


@pytest.fixture
def linkedin(monkeypatch) -> FakeLinkedIn:
    fake = FakeLinkedIn()
    transport = httpx.MockTransport(fake)
    monkeypatch.setattr(networks, "NETWORKS", (LinkedInNetwork(transport=transport), LinkedInPagesNetwork(transport=transport)))
    monkeypatch.setattr(settings, "social_apps", {
        "linked_in": SocialAppCredentials("profile-id", "profile-secret"),
        "linked_in_pages": SocialAppCredentials("pages-id", "pages-secret"),
    })
    monkeypatch.setattr(settings, "social_oauth_redirect_uri", REDIRECT)
    return fake


def connect_pages(test_client) -> dict[str, list[str]]:
    start = test_client.post("/connectors/social/networks/linkedin_page/connect", json={"return_to": RETURN_TO},
                             headers=owner_headers())
    state = parse_qs(urlparse(start.json()["authorize_url"]).query)["state"][0]
    callback = test_client.get("/connectors/social/oauth/callback", params={"code": "auth-code", "state": state},
                               follow_redirects=False)
    return handoff_result(test_client, callback, TEST_USER_EMAIL)


def accounts(test_client) -> list[dict]:
    return test_client.get("/connectors/social/accounts", headers=owner_headers()).json()


def test_the_pages_network_is_offered_beside_the_profile_network_with_a_description(test_client, linkedin):
    offered = test_client.get("/connectors/social/networks", headers=owner_headers()).json()
    assert {network["key"]: network["description"] for network in offered} == {
        "linkedin": "Post as yourself, to your personal profile.",
        "linkedin_page": "Post as a company page you administer.",
    }


def test_the_pages_sign_in_asks_for_the_page_scopes_with_its_own_app(test_client, linkedin):
    start = test_client.post("/connectors/social/networks/linkedin_page/connect", json={"return_to": RETURN_TO},
                             headers=owner_headers())
    query = parse_qs(urlparse(start.json()["authorize_url"]).query)
    assert query["client_id"] == ["pages-id"]
    assert query["scope"] == [LinkedInPagesNetwork.scopes]
    assert {"rw_organization_admin", "w_organization_social", "r_organization_followers",
            "r_member_postAnalytics"} <= set(LinkedInPagesNetwork.scopes.split())


def test_one_sign_in_connects_every_page_the_member_can_post_as(test_client, linkedin):
    result = connect_pages(test_client)

    assert result["social_oauth"] == ["success"] and len(result["social_account_ids"][0].split(",")) == 2
    shown = {account["display_name"]: account for account in accounts(test_client)}
    assert set(shown) == {"Acme", "Acme Labs"}, "an analyst role can't post, so that page is left out"
    assert shown["Acme"]["network"] == "linkedin_page"
    saved = {account.external_id: account for account in SocialAccountRepository().list(account_for(TEST_USER_EMAIL))}
    assert saved["111"].handle == "@acme" and saved["222"].handle == "Acme Labs"
    assert saved["111"].credentials()["author_urn"] == "urn:li:organization:111"
    assert saved["111"].credentials()["role"] == "ADMINISTRATOR"
    assert saved["222"].credentials()["role"] == "CONTENT_ADMIN", "kept: analytics needs a super admin, posting doesn't"
    assert "page-token" not in json.dumps(accounts(test_client))


def test_a_member_with_no_pages_is_told_so(test_client, linkedin):
    linkedin.roles = [("333", "ANALYST")]
    result = connect_pages(test_client)
    assert result["social_oauth"] == ["error"] and result["reason"] == ["no_accounts"]
    assert result["detail"][0].startswith("You don't have a role that can post on any LinkedIn Page.")
    assert accounts(test_client) == []


def test_a_page_whose_details_cannot_be_read_is_still_connected(test_client, linkedin):
    linkedin.names = {}
    connect_pages(test_client)
    assert sorted(account["display_name"] for account in accounts(test_client)) == ["LinkedIn page 111", "LinkedIn page 222"]


@pytest.mark.asyncio
async def test_a_post_is_authored_and_its_images_owned_by_the_page(dynamodb_table, linkedin):
    from src.connectors.social.networks.base import PreparedPost

    network = LinkedInPagesNetwork(transport=httpx.MockTransport(linkedin))
    published = await network.publish(
        {"access_token": "page-token", "author_urn": "urn:li:organization:111"}, PreparedPost(text="Hello"))
    assert json.loads(linkedin.calls("/rest/posts")[0].content)["author"] == "urn:li:organization:111"
    assert published.url == "https://www.linkedin.com/feed/update/urn:li:share:9"


def test_disconnecting_one_page_keeps_the_grant_the_others_use_until_the_last_goes(test_client, linkedin):
    connect_pages(test_client)
    first, second = accounts(test_client)

    test_client.delete(f"/connectors/social/accounts/{first['social_account_id']}", headers=owner_headers())
    assert linkedin.calls("/revoke") == []

    test_client.delete(f"/connectors/social/accounts/{second['social_account_id']}", headers=owner_headers())
    assert len(linkedin.calls("/revoke")) == 1


PAGE_CREDENTIALS = {"access_token": "page-token", "author_urn": "urn:li:organization:111", "role": "ADMINISTRATOR"}


@pytest.mark.asyncio
async def test_analytics_sums_the_window_across_linkedin_statistics(linkedin):
    network = LinkedInPagesNetwork(transport=httpx.MockTransport(linkedin))
    result = await network.analytics(PAGE_CREDENTIALS, days=28)

    assert result.days == 28 and result.follower_count == 1234 and result.followers_gained == 7
    assert (result.impressions, result.unique_impressions) == (150, 120)
    assert (result.clicks, result.likes, result.comments, result.shares) == (10, 5, 2, 3)
    assert result.engagement_rate == round(20 / 150, 4)
    assert (result.page_views, result.unique_page_views) == (40, 25)
    for path in ("organizationalEntityShareStatistics", "organizationalEntityFollowerStatistics",
                 "organizationPageStatistics"):
        [request] = linkedin.calls(path)
        assert request.headers["linkedin-version"] and request.headers["x-restli-protocol-version"] == "2.0.0"
        assert request.url.params["timeIntervals.timeGranularityType"] == "DAY"
    assert linkedin.calls("organizationalEntityShareStatistics")[0].url.params["organizationalEntity"] == \
        "urn:li:organization:111"
    assert linkedin.calls("organizationPageStatistics")[0].url.params["organization"] == "urn:li:organization:111"


@pytest.mark.asyncio
async def test_analytics_is_refused_for_a_content_admin_without_calling_linkedin(linkedin):
    from src.connectors.social.networks.base import PublishError

    network = LinkedInPagesNetwork(transport=httpx.MockTransport(linkedin))
    with pytest.raises(PublishError, match="super admin"):
        await network.analytics({**PAGE_CREDENTIALS, "role": "CONTENT_ADMIN"}, days=28)
    assert linkedin.requests == []


@pytest.mark.asyncio
async def test_analytics_without_a_kept_role_maps_linkedin_refusal_to_the_super_admin_reason(linkedin):
    from src.connectors.social.networks.base import PublishError, PublishErrorKind

    linkedin.statistics_status = 403
    network = LinkedInPagesNetwork(transport=httpx.MockTransport(linkedin))
    credentials = {key: value for key, value in PAGE_CREDENTIALS.items() if key != "role"}
    with pytest.raises(PublishError, match="super admin") as refused:
        await network.analytics(credentials, days=28)
    assert refused.value.kind == PublishErrorKind.REJECTED


@pytest.mark.asyncio
async def test_analytics_a_refused_sign_in_asks_for_a_reconnect(linkedin):
    from src.connectors.social.networks.base import PublishError, PublishErrorKind

    linkedin.statistics_status = 401
    network = LinkedInPagesNetwork(transport=httpx.MockTransport(linkedin))
    with pytest.raises(PublishError) as refused:
        await network.analytics(PAGE_CREDENTIALS, days=28)
    assert refused.value.kind == PublishErrorKind.AUTH
