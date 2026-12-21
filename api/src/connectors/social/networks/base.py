"""What a social network is to the rest of the platform. Everything that varies by network lives behind this
protocol, so a new network is one file in this folder and one line in `networks/__init__.py`."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from enum import Enum
from typing import Any, Protocol


class ConnectError(Exception):
    """Connecting an account failed. The message is safe to log: it never holds a token or a secret."""


class NothingToPostAs(ConnectError):
    """The sign-in worked but granted no identity that can post (no Page chosen, or only an analyst role).

    The message is for the person: what went wrong and what to do, in the network's own terms. `diagnostic` is for
    the log (permission names, counts), never a token."""

    def __init__(self, message: str, diagnostic: str = "") -> None:
        super().__init__(message)
        self.diagnostic = diagnostic


@dataclass(frozen=True)
class ConnectedProfile:
    """One postable identity a sign-in granted: a member, a Page, a professional account."""

    external_id: str
    handle: str
    display_name: str
    avatar_url: str | None
    #: Opaque to everything but the strategy that wrote it; stored encrypted
    credentials: dict[str, Any]
    scopes: str = ""
    expires_at: datetime | None = None
    #: The network's id for the person who granted access (Meta's app-scoped user id). Meta's deauthorize and
    #: data-deletion callbacks name only that, so it finds the accounts. Not secret.
    grant_id: str | None = None


class PublishErrorKind(str, Enum):
    #: The network refused the token: the person has to connect again.
    AUTH = "auth"
    #: The network refused this post (too long, not allowed). Retrying the same post won't help.
    REJECTED = "rejected"
    RATE_LIMITED = "rate_limited"
    #: Failed before anything was created, so trying again is safe.
    TRANSIENT = "transient"
    #: The create call may or may not have gone through (timeout, 5xx). Never retried: it could post twice.
    UNCERTAIN = "uncertain"


class PublishError(Exception):
    """Posting failed. The message is safe to show the person and the agent: it never holds a token."""

    def __init__(self, kind: PublishErrorKind, message: str) -> None:
        super().__init__(message)
        self.kind = kind


@dataclass(frozen=True)
class DocumentLimits:
    """The documents a network posts (LinkedIn shows one as a swipeable carousel of its pages)."""

    #: File extensions, lower case with the dot, that the network accepts
    formats: tuple[str, ...]
    max_bytes: int


@dataclass(frozen=True)
class NetworkLimits:
    """What a network accepts in one post. The agent is told these before it offers to post."""

    max_text: int
    #: How many images one post takes; 0 is a text-only network
    max_images: int = 0
    requires_image: bool = False
    #: The longest side and the file size a post's image may have; `media.prepare` fits each image to them
    max_image_side: int = 4096
    max_image_bytes: int = 8 * 1024 * 1024
    #: How the network counts text (Threads counts an emoji as its UTF-8 bytes)
    text_length: Callable[[str], int] = len
    #: The width / height range the network accepts (Instagram); an image outside it is padded onto white
    aspect_range: tuple[float, float] | None = None
    max_hashtags: int | None = None
    max_mentions: int | None = None
    #: The network fetches each image from a public URL (Threads, Instagram) instead of receiving its bytes
    public_media: bool = False
    #: None: the network doesn't post documents. A post carries one document or images, never both.
    documents: DocumentLimits | None = None


@dataclass(frozen=True)
class PreparedImage:
    """An image fitted to one network's limits."""

    data: bytes
    mime_type: str
    alt_text: str = ""
    #: For a `public_media` network: where it fetches this rendition from
    url: str | None = None


@dataclass(frozen=True)
class PreparedDocument:
    """A document checked against one network's limits: its bytes are what its name says."""

    data: bytes
    filename: str
    mime_type: str
    #: What the network shows above the document
    title: str


@dataclass(frozen=True)
class PreparedPost:
    text: str
    images: tuple[PreparedImage, ...] = ()
    document: PreparedDocument | None = None


@dataclass(frozen=True)
class PublishedPost:
    external_id: str
    url: str | None = None


@dataclass(frozen=True)
class RecentPost:
    """One post the account already published, as `recent_posts` reads it back."""

    external_id: str
    posted_at: datetime
    text: str
    url: str | None
    #: "text", "image", "carousel", "video" or "other"
    media: str


@dataclass(frozen=True)
class AccountAnalytics:
    """How an account performed over a window, as `analytics` reads it back. Counts are the network's own;
    a field is None when the network doesn't report it (never a made-up zero)."""

    #: Days the window covers, ending today
    days: int
    #: Followers right now (not windowed), when the network reports a total
    follower_count: int | None = None
    followers_gained: int | None = None
    impressions: int | None = None
    unique_impressions: int | None = None
    clicks: int | None = None
    likes: int | None = None
    comments: int | None = None
    shares: int | None = None
    #: Engagements per impression over the window, as a fraction
    engagement_rate: float | None = None
    page_views: int | None = None
    unique_page_views: int | None = None


@dataclass(frozen=True)
class RefreshedCredentials:
    """A renewed token, to be saved before it is used."""

    credentials: dict[str, Any]
    expires_at: datetime | None


class SocialNetwork(Protocol):
    key: str
    display_name: str
    #: One line for the dashboard: what connecting this network lets the agent post as ("your profile", "a page")
    description: str
    #: A brand mark key the dashboard knows (`spa/src/assets/connectors/<icon>.svg`)
    icon: str
    #: One sign-in connects several accounts on one token (a member's pages): disconnecting one must not end the grant
    shares_grant: bool
    #: Names its OAuth app in the environment: `SOCIAL_<APP>_CLIENT_ID` / `_CLIENT_SECRET` (see `settings.social_app`)
    app: str
    limits: NetworkLimits
    #: `recent_posts` works; a network whose scopes can't read the account's posts says False
    reads_posts: bool
    #: `analytics` works; a network whose scopes can't read performance says False
    reads_analytics: bool

    def configured(self) -> bool:
        """Its OAuth app is registered: the network is offered only then."""
        ...

    def authorize_url(self, state: str, code_challenge: str) -> str:
        """Where to send the person to sign in. A network without PKCE ignores the challenge."""
        ...

    async def complete(self, code: str, code_verifier: str) -> list[ConnectedProfile]:
        """Exchange the sign-in's code for the identities it granted (usually one). Raises ConnectError."""
        ...

    async def fresh_credentials(self, credentials: dict[str, Any]) -> RefreshedCredentials | None:
        """New credentials when the token should be renewed now, else None. Raises PublishError(AUTH) when the
        network refuses to renew it."""
        ...

    async def revoke(self, credentials: dict[str, Any]) -> None:
        """Best effort: end the grant at the network when the account is disconnected."""
        ...

    async def publish(self, credentials: dict[str, Any], post: PreparedPost) -> PublishedPost:
        """Create the post. Raises PublishError, classified so the publisher knows whether a retry is safe."""
        ...

    async def recent_posts(self, credentials: dict[str, Any], limit: int) -> list[RecentPost]:
        """The account's own newest posts, newest first. Raises PublishError."""
        ...

    async def analytics(self, credentials: dict[str, Any], days: int) -> AccountAnalytics:
        """Performance over the last `days` days. Raises PublishError."""
        ...
