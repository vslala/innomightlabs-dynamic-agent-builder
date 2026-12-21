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
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import quote

import httpx

from src.connectors.social.networks.base import (
    AccountAnalytics,
    ConnectedProfile,
    ConnectError,
    NothingToPostAs,
    PublishError,
    PublishErrorKind,
)
from src.connectors.social.networks.linkedin import (
    TIMEOUT_SECONDS,
    LinkedInNetwork,
    _expiry,
    _headers,
    _json,
)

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
ORGANIZATION_PREFIX = "urn:li:organization:"


class LinkedInPagesNetwork(LinkedInNetwork):
    key = "linkedin_page"
    display_name = "LinkedIn Pages"
    description = "Post as a company page you administer."
    shares_grant = True
    app = "linked_in_pages"
    #: The Community Management grant reads page performance as well as posting (`rw_organization_admin`)
    reads_analytics = True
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

    async def analytics(self, credentials: dict[str, Any], days: int) -> AccountAnalytics:
        # Pages connected before the role was kept have none: try, and let LinkedIn's 403 say it plainly below.
        role = credentials.get("role")
        if role and role != ANALYTICS_ROLE:
            raise PublishError(PublishErrorKind.REJECTED,
                               "LinkedIn only gives page analytics to a Page super admin. "
                               "Ask one to make you a super admin, then reconnect the page.")
        urn = str(credentials["author_urn"])
        headers = _headers(str(credentials["access_token"]))
        window = _window(days)
        try:
            async with httpx.AsyncClient(transport=self._transport, timeout=TIMEOUT_SECONDS) as client:
                shares, followers, page, size = await asyncio.gather(
                    self._statistics(client, headers, SHARE_STATISTICS_URL,
                                     {"q": "organizationalEntity", "organizationalEntity": urn, **window}),
                    self._statistics(client, headers, FOLLOWER_STATISTICS_URL,
                                     {"q": "organizationalEntity", "organizationalEntity": urn, **window}),
                    # Page statistics name the page `organization`, the others `organizationalEntity`
                    self._statistics(client, headers, PAGE_STATISTICS_URL,
                                     {"q": "organization", "organization": urn, **window}),
                    self._statistics(client, headers, f"{NETWORK_SIZES_URL}/{quote(urn, safe='')}",
                                     {"edgeType": "COMPANY_FOLLOWED_BY_MEMBER"}),
                )
        except httpx.HTTPError as error:
            # A read creates nothing, so trying again is always safe
            raise PublishError(PublishErrorKind.TRANSIENT, "Could not reach LinkedIn") from error
        return _analytics(days, shares, followers, page, size)

    async def _statistics(self, client: httpx.AsyncClient, headers: dict[str, str], url: str,
                          params: dict[str, Any]) -> dict[str, Any]:
        response = await client.get(url, params=params, headers=headers)
        if response.status_code == 200:
            return _json(response)
        raise _read_error(response)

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


def _window(days: int) -> dict[str, Any]:
    """The last `days` days, daily. LinkedIn's statistics lag a day or two, so the newest buckets may be empty."""
    end = datetime.now(UTC)
    start = end - timedelta(days=days)
    return {
        "timeIntervals.timeGranularityType": "DAY",
        "timeIntervals.timeRange.start": int(start.timestamp() * 1000),
        "timeIntervals.timeRange.end": int(end.timestamp() * 1000),
    }


def _analytics(days: int, shares: dict[str, Any], followers: dict[str, Any], page: dict[str, Any],
               size: dict[str, Any]) -> AccountAnalytics:
    """LinkedIn's four statistics answers, summed over the window, in the platform's own names."""
    totals = [_nested(element, "totalShareStatistics") for element in _elements(shares)]
    gains = [_nested(element, "followerGains") for element in _elements(followers)]
    views = [_nested(element, "totalPageStatistics", "views", "allPageViews") for element in _elements(page)]
    impressions = _sum(totals, "impressionCount")
    engagements = sum(_sum(totals, field) or 0 for field in ("clickCount", "likeCount", "commentCount", "shareCount"))
    return AccountAnalytics(
        days=days,
        follower_count=_count(size.get("firstDegreeSize")),
        followers_gained=_sum(gains, "organicFollowerGain", "paidFollowerGain"),
        impressions=impressions,
        unique_impressions=_sum(totals, "uniqueImpressionsCount"),
        clicks=_sum(totals, "clickCount"),
        likes=_sum(totals, "likeCount"),
        comments=_sum(totals, "commentCount"),
        shares=_sum(totals, "shareCount"),
        engagement_rate=round(engagements / impressions, 4) if impressions else None,
        page_views=_sum(views, "pageViews"),
        unique_page_views=_sum(views, "uniquePageViews"),
    )


def _elements(body: dict[str, Any]) -> list[dict[str, Any]]:
    elements = body.get("elements")
    return [element for element in elements if isinstance(element, dict)] if isinstance(elements, list) else []


def _nested(element: dict[str, Any], *keys: str) -> dict[str, Any]:
    """Walk nested objects, answering {} where LinkedIn left a level out (a quiet day has no statistics)."""
    current: Any = element
    for key in keys:
        current = current.get(key) if isinstance(current, dict) else None
    return current if isinstance(current, dict) else {}


def _sum(rows: list[dict[str, Any]], *fields: str) -> int | None:
    """The fields summed over the window; None when LinkedIn reported none of them, so absence isn't read as zero."""
    counts = [_count(row.get(field)) for row in rows for field in fields]
    reported = [count for count in counts if count is not None]
    return sum(reported) if reported else None


def _count(value: Any) -> int | None:
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def _read_error(response: httpx.Response) -> PublishError:
    """Reading failed. Unlike posting there is no uncertain case: nothing was created."""
    status = response.status_code
    if status == 401:
        return PublishError(PublishErrorKind.AUTH, "LinkedIn no longer accepts this sign-in")
    if status == 403:
        return PublishError(PublishErrorKind.REJECTED,
                            "LinkedIn only gives page analytics to a Page super admin. "
                            "Ask one to make you a super admin, then reconnect the page.")
    if status == 429:
        return PublishError(PublishErrorKind.RATE_LIMITED, "LinkedIn is limiting how often analytics can be read")
    if status >= 500:
        return PublishError(PublishErrorKind.TRANSIENT, f"LinkedIn failed while reading analytics ({status})")
    detail = str(_json(response).get("message") or "")[:200]
    return PublishError(PublishErrorKind.REJECTED,
                        f"LinkedIn refused the analytics request ({status}){': ' + detail if detail else ''}")
