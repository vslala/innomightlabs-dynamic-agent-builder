"""LinkedIn company pages. Posting as a page is a different LinkedIn product (the Community Management API, with its own
review) and so its own OAuth app: this network has its own client id and secret, but is otherwise LinkedIn, so it
inherits connecting, posting and revoking from `LinkedInNetwork`.

One sign-in connects every page the member administers, one account each. They share the member's token, so
reconnecting any of them refreshes all of them.

Analytics is the other half of the Community Management API: the same grant that posts as a page reads how the page
performed, so an agent can measure what it published instead of posting blind. LinkedIn only gives statistics to a
page's super admin (`ADMINISTRATOR`); a content admin can post but not read them, which is why the role is kept.
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass
from datetime import UTC, date, datetime, timedelta
from typing import Any
from urllib.parse import quote

import httpx

from src.connectors.social.networks.base import (
    AccountAnalytics,
    ConnectedProfile,
    ConnectError,
    DailyMetrics,
    NothingToPostAs,
    PostPerformance,
    PublishError,
    PublishErrorKind,
    RecentPost,
)
from src.connectors.social.networks.linkedin import (
    TIMEOUT_SECONDS,
    LinkedInNetwork,
    _expiry,
    _headers,
    _json,
    unescape_commentary,
)
from src.connectors.social.networks.reading import count, read_error, total

ACLS_URL = "https://api.linkedin.com/rest/organizationAcls"
ORGANIZATIONS_URL = "https://api.linkedin.com/rest/organizations"
SHARE_STATISTICS_URL = "https://api.linkedin.com/rest/organizationalEntityShareStatistics"
FOLLOWER_STATISTICS_URL = "https://api.linkedin.com/rest/organizationalEntityFollowerStatistics"
PAGE_STATISTICS_URL = "https://api.linkedin.com/rest/organizationPageStatistics"
NETWORK_SIZES_URL = "https://api.linkedin.com/rest/networkSizes"
#: The roles that may publish for a page
POSTING_ROLES = {"ADMINISTRATOR", "CONTENT_ADMIN"}
#: The only role LinkedIn gives page statistics to
ANALYTICS_ROLE = "ADMINISTRATOR"
NEEDS_SUPER_ADMIN = ("LinkedIn only gives page analytics to a Page super admin. "
                     "Ask one to make you a super admin, then reconnect the page.")
ORGANIZATION_PREFIX = "urn:li:organization:"
POSTS_URL = "https://api.linkedin.com/rest/posts"
#: Posts per statistics call
STATISTICS_BATCH = 20
#: Statistics parameters whose value is a Restli list, already encoded
RESTLI_LISTS = {"shares"}
POST_URL = "https://www.linkedin.com/feed/update/"

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class LinkedInPageAnalytics(AccountAnalytics):
    """A page's performance, with the figures only LinkedIn reports."""

    #: Distinct members who saw a post
    unique_impressions: int | None = None
    page_views: int | None = None
    unique_page_views: int | None = None


class LinkedInPagesNetwork(LinkedInNetwork):
    key = "linkedin_page"
    display_name = "LinkedIn Pages"
    description = "Post as a company page you administer."
    shares_grant = True
    app = "linked_in_pages"
    #: `r_organization_social` reads the page's posts, which a member's sign-in can't
    reads_posts = True
    #: Every scope the Pages app is granted. LinkedIn refuses a scope the app doesn't hold before sign-in
    #: (`unauthorized_scope_error`): it grants `rw_organization_admin`, for instance, not `r_organization_admin`.
    scopes = " ".join((
        "r_member_postAnalytics",
        "r_organization_followers",
        "r_organization_social",
        "rw_organization_admin",
        "r_organization_social_feed",
        "w_member_social",
        "r_member_profileAnalytics",
        "w_organization_social",
        "r_basicprofile",
        "w_organization_social_feed",
        "w_member_social_feed",
        "r_1st_connections_size",
    ))

    async def complete(self, code: str, code_verifier: str) -> list[ConnectedProfile]:
        async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT_SECONDS) as client:
            tokens = await self._exchange(client, code)
            headers = _headers(str(tokens["access_token"]))
            pages = await self._administered_pages(client, headers)
            if not pages:
                raise NothingToPostAs(
                    "You don't have a role that can post on any LinkedIn Page. Ask a Page super admin to make you a "
                    "content admin, then connect again.")
            names = {page_id: await self._page(client, headers, page_id) for page_id in pages}

        expires_at = _expiry(tokens)
        return [
            ConnectedProfile(
                external_id=page_id,
                handle=handle,
                display_name=name,
                avatar_url=None,
                credentials={
                    "access_token": tokens["access_token"],
                    "expires_at": expires_at.isoformat(),
                    "author_urn": f"{ORGANIZATION_PREFIX}{page_id}",
                    # Kept because posting and analytics need different roles (see the module docstring)
                    "role": pages[page_id],
                },
                scopes=str(tokens.get("scope") or self.scopes),
                expires_at=expires_at,
            )
            for page_id, (name, handle) in names.items()
        ]

    async def analytics(self, credentials: dict[str, Any], days: int) -> LinkedInPageAnalytics:
        # Pages connected before the role was kept have none: try, and let LinkedIn's 403 say it plainly.
        role = credentials.get("role")
        if role and role != ANALYTICS_ROLE:
            raise PublishError(PublishErrorKind.REJECTED, NEEDS_SUPER_ADMIN)
        urn = str(credentials["author_urn"])
        headers = _headers(str(credentials["access_token"]))
        window = _window(days)
        async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT_SECONDS) as client:
            answers = await asyncio.gather(
                self._statistics(client, headers, SHARE_STATISTICS_URL,
                                 {"q": "organizationalEntity", "organizationalEntity": urn, **window}),
                self._statistics(client, headers, FOLLOWER_STATISTICS_URL,
                                 {"q": "organizationalEntity", "organizationalEntity": urn, **window}),
                # Page statistics name the page `organization`, the others `organizationalEntity`
                self._statistics(client, headers, PAGE_STATISTICS_URL,
                                 {"q": "organization", "organization": urn, **window}),
                self._statistics(client, headers, f"{NETWORK_SIZES_URL}/{quote(urn, safe='')}",
                                 {"edgeType": "COMPANY_FOLLOWED_BY_MEMBER"}),
                return_exceptions=True,
            )
        shares, followers, page, size = _answered(answers)
        return _analytics(days, shares, followers, page, size)

    async def recent_posts(self, credentials: dict[str, Any], limit: int) -> list[RecentPost]:
        """The page's own newest posts, which is what lets analytics' daily figures be matched to the day a post went out."""
        headers = {**_headers(str(credentials["access_token"])), "X-RestLi-Method": "FINDER"}
        params = {"q": "author", "author": str(credentials["author_urn"]), "count": limit, "sortBy": "CREATED"}
        try:
            async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT_SECONDS) as client:
                response = await client.get(f"{POSTS_URL}?{_query(params)}", headers=headers)
        except httpx.HTTPError as error:
            raise PublishError(PublishErrorKind.TRANSIENT, "Could not reach LinkedIn") from error
        if response.status_code != 200:
            raise read_error(response, "LinkedIn", forbidden="LinkedIn didn't let this sign-in read the page's posts. Reconnect the page.")
        return [_recent_post(element) for element in _elements(_json(response)) if element.get("lifecycleState") == "PUBLISHED"]

    async def post_analytics(self, credentials: dict[str, Any], limit: int) -> list[PostPerformance]:
        """Each of the page's newest posts with its lifetime figures. A post LinkedIn has no figures for yet keeps None."""
        if (role := credentials.get("role")) and role != ANALYTICS_ROLE:
            raise PublishError(PublishErrorKind.REJECTED, NEEDS_SUPER_ADMIN)
        posts = await self.recent_posts(credentials, limit)
        urn = str(credentials["author_urn"])
        headers = _headers(str(credentials["access_token"]))
        #: LinkedIn takes a post's urn under `shares` or `ugcPosts` depending on what kind of post it is
        async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT_SECONDS) as client:
            answers = [await self._statistics(client, headers, SHARE_STATISTICS_URL,
                                              {"q": "organizationalEntity", "organizationalEntity": urn, **selection})
                       for selection in _selections([post.external_id for post in posts])]
        stats = {str(element.get("share") or element.get("ugcPost") or ""): _nested(element, "totalShareStatistics")
                 for answer in answers for element in _elements(answer)}
        # LinkedIn leaves out a post with no activity, and says to read it as zero
        return [_performance(post, stats.get(post.external_id, {})) for post in posts]

    async def _statistics(self, client: httpx.AsyncClient, headers: dict[str, str], url: str,
                          params: dict[str, Any]) -> dict[str, Any]:
        try:
            response = await client.get(f"{url}?{_query(params)}", headers=headers)
        except httpx.HTTPError as error:
            log.warning("LinkedIn statistics read %s failed: could not reach LinkedIn (%s)", url.rsplit("/", 1)[-1], type(error).__name__)
            raise PublishError(PublishErrorKind.TRANSIENT, "Could not reach LinkedIn") from error
        if response.status_code == 200:
            return _json(response)
        # LinkedIn's error body names the rejected parameter or permission and carries no secret. The caller keeps the
        # other reads going, so this line is the only place the real reason is visible.
        log.warning("LinkedIn statistics read %s answered %s: %s", url.rsplit("/", 1)[-1], response.status_code, response.text[:500])
        raise read_error(response, "LinkedIn", forbidden=NEEDS_SUPER_ADMIN)

    async def _administered_pages(self, client: httpx.AsyncClient, headers: dict[str, str]) -> dict[str, str]:
        """Page id -> the member's role on it, for every page they may post as."""
        response = await client.get(ACLS_URL, params={"q": "roleAssignee", "state": "APPROVED", "count": 100}, headers=headers)
        if response.status_code != 200:
            raise ConnectError(f"LinkedIn did not list the member's pages ({response.status_code})")
        return {
            str(element["organization"]).removeprefix(ORGANIZATION_PREFIX): str(element["role"])
            for element in _json(response).get("elements", [])
            if element.get("role") in POSTING_ROLES and str(element.get("organization", "")).startswith(ORGANIZATION_PREFIX)
        }

    async def _page(self, client: httpx.AsyncClient, headers: dict[str, str], page_id: str) -> tuple[str, str]:
        """(name, handle). A page whose details can't be read is still postable, so it keeps a plain name."""
        response = await client.get(f"{ORGANIZATIONS_URL}/{page_id}", headers=headers)
        details: dict[str, Any] = _json(response) if response.status_code == 200 else {}
        name = str(details.get("localizedName") or f"LinkedIn page {page_id}")
        vanity = str(details.get("vanityName") or "")
        return name, f"@{vanity}" if vanity else name


def _selections(post_ids: list[str]) -> list[dict[str, str]]:
    """The statistics parameters that pick these posts, in batches LinkedIn answers: shares go as one Restli list,
    UGC posts as numbered parameters (the two forms its documentation shows)."""
    shares = [post_id for post_id in post_ids if ":share:" in post_id]
    ugc_posts = [post_id for post_id in post_ids if ":ugcPost:" in post_id]
    return [
        *({"shares": f"List({','.join(quote(urn, safe='') for urn in batch)})"} for batch in _batches(shares)),
        *({f"ugcPosts[{index}]": urn for index, urn in enumerate(batch)} for batch in _batches(ugc_posts)),
    ]


def _batches(urns: list[str]) -> list[list[str]]:
    return [urns[start:start + STATISTICS_BATCH] for start in range(0, len(urns), STATISTICS_BATCH)]


def _query(params: dict[str, Any]) -> str:
    """The query string, with the Restli structures left readable: LinkedIn rejects the percent-encoded parentheses,
    colons and commas httpx would send for `timeIntervals` (`PARAM_INVALID`), and the list values arrive encoded
    already. Every other value is encoded."""
    return "&".join(
        f"{name}={value if name in RESTLI_LISTS else quote(str(value), safe='(),:' if name == 'timeIntervals' else '')}"
        for name, value in params.items()
    )


def _window(days: int) -> dict[str, Any]:
    """The last `days` days, daily. LinkedIn's statistics lag a day or two, so the newest buckets may be empty.
    Sent as one Restli 2.0 value: the dotted `timeIntervals.timeRange.start` form is refused with 400
    `QUERY_PARAM_NOT_ALLOWED` on these endpoints."""
    end = datetime.now(UTC)
    start = end - timedelta(days=days)
    time_range = f"(start:{int(start.timestamp() * 1000)},end:{int(end.timestamp() * 1000)})"
    return {"timeIntervals": f"(timeRange:{time_range},timeGranularityType:DAY)"}


def _answered(answers: tuple[dict[str, Any] | BaseException, ...]) -> list[dict[str, Any]]:
    """The four statistics answers, an empty one where a single read failed so the rest still report.
    Raised when the sign-in is refused (every read would be) or when nothing could be read at all."""
    failures = [answer for answer in answers if isinstance(answer, BaseException)]
    refused = [failure for failure in failures if isinstance(failure, PublishError) and failure.kind == PublishErrorKind.AUTH]
    if refused or len(failures) == len(answers):
        raise (refused or failures)[0]
    return [{} if isinstance(answer, BaseException) else answer for answer in answers]


def _analytics(days: int, shares: dict[str, Any], followers: dict[str, Any], page: dict[str, Any],
               size: dict[str, Any]) -> LinkedInPageAnalytics:
    """LinkedIn's four statistics answers, summed over the window; what LinkedIn didn't report stays None."""
    totals = [_nested(element, "totalShareStatistics") for element in _elements(shares)]
    gains = [_nested(element, "followerGains") for element in _elements(followers)]
    views = [_nested(element, "totalPageStatistics", "views", "allPageViews") for element in _elements(page)]
    impressions = total(totals, "impressionCount")
    engagements = _engagements(totals)
    return LinkedInPageAnalytics(
        days=days,
        followers=count(size.get("firstDegreeSize")),
        followers_gained=total(gains, "organicFollowerGain", "paidFollowerGain"),
        impressions=impressions,
        unique_impressions=total(totals, "uniqueImpressionsCount"),
        clicks=total(totals, "clickCount"),
        likes=total(totals, "likeCount"),
        comments=total(totals, "commentCount"),
        shares=total(totals, "shareCount"),
        engagement_rate=round(engagements / impressions, 4) if impressions else None,
        page_views=total(views, "pageViews"),
        unique_page_views=total(views, "uniquePageViews"),
        daily=_daily(shares, followers, page),
    )


def _engagements(rows: list[dict[str, Any]]) -> int:
    return sum(total(rows, field) or 0 for field in ("clickCount", "likeCount", "commentCount", "shareCount"))


def _daily(shares: dict[str, Any], followers: dict[str, Any], page: dict[str, Any]) -> tuple[DailyMetrics, ...]:
    """The three daily answers merged by day, oldest first. A day keeps only the metrics LinkedIn reported for it."""
    days: dict[date, dict[str, int | float]] = {}

    def add(element: dict[str, Any], values: dict[str, int | float | None]) -> None:
        start = count(_nested(element, "timeRange").get("start"))
        if start is None:
            return
        reported = {name: value for name, value in values.items() if value is not None}
        days.setdefault(datetime.fromtimestamp(start / 1000, UTC).date(), {}).update(reported)

    for element in _elements(shares):
        stats = [_nested(element, "totalShareStatistics")]
        impressions = total(stats, "impressionCount")
        add(element, {
            "impressions": impressions, "unique_impressions": total(stats, "uniqueImpressionsCount"),
            "clicks": total(stats, "clickCount"), "likes": total(stats, "likeCount"),
            "comments": total(stats, "commentCount"), "shares": total(stats, "shareCount"),
            # A day with no impressions has no rate, not a rate of zero
            "engagement_rate": round(_engagements(stats) / impressions, 4) if impressions else None,
        })
    for element in _elements(followers):
        add(element, {"followers_gained": total([_nested(element, "followerGains")], "organicFollowerGain", "paidFollowerGain")})
    for element in _elements(page):
        views = [_nested(element, "totalPageStatistics", "views", "allPageViews")]
        add(element, {"page_views": total(views, "pageViews"), "unique_page_views": total(views, "uniquePageViews")})
    return tuple(DailyMetrics(day, days[day]) for day in sorted(days))


def _performance(post: RecentPost, stats: dict[str, Any]) -> PostPerformance:
    impressions = count(stats.get("impressionCount")) or 0
    return PostPerformance(
        post=post,
        impressions=impressions,
        clicks=count(stats.get("clickCount")) or 0,
        likes=count(stats.get("likeCount")) or 0,
        comments=count(stats.get("commentCount")) or 0,
        shares=count(stats.get("shareCount")) or 0,
        engagement_rate=round(_engagements([stats]) / impressions, 4) if impressions else None,
    )


def _recent_post(element: dict[str, Any]) -> RecentPost:
    post_id = str(element.get("id") or "")
    posted = count(element.get("publishedAt")) or count(element.get("createdAt")) or 0
    return RecentPost(
        external_id=post_id,
        posted_at=datetime.fromtimestamp(posted / 1000, UTC),
        text=unescape_commentary(str(element.get("commentary") or "")),
        url=f"{POST_URL}{post_id}" if post_id else None,
        media=_media_kind(element.get("content")),
    )


def _media_kind(content: Any) -> str:
    """"text", "image", "carousel", "video" or "other", from the shape of the post's content."""
    if not isinstance(content, dict) or not content:
        return "text"
    if "multiImage" in content:
        return "carousel"
    media = str(_nested(content, "media").get("id") or "")
    return "image" if ":image:" in media else "video" if ":video:" in media else "other"


def _elements(body: dict[str, Any]) -> list[dict[str, Any]]:
    elements = body.get("elements")
    return [element for element in elements if isinstance(element, dict)] if isinstance(elements, list) else []


def _nested(element: dict[str, Any], *keys: str) -> dict[str, Any]:
    """Walk nested objects, answering {} where LinkedIn left a level out (a quiet day has no statistics)."""
    current: Any = element
    for key in keys:
        current = current.get(key) if isinstance(current, dict) else None
    return current if isinstance(current, dict) else {}
