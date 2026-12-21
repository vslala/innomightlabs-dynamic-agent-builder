from __future__ import annotations

from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import uuid4, uuid5, NAMESPACE_URL

from src.connectors.social.models import SocialAccount
from src.connectors.social.networks import network_for
from src.connectors.social.networks.base import (
    AnalyticsReader,
    PostAnalyticsReader,
    PostPerformance,
    PublishError,
    PublishErrorKind,
    RecentPost,
    SocialNetwork,
)
from src.connectors.social.publisher import PublishRequest, SocialPublisher
from src.connectors.social.repository import SocialAccountRepository
from src.consent.preview import FieldsBlock, ImagesBlock, PreviewField, PreviewImage, PreviewTarget, TargetsBlock, TextBlock
from src.skills.runtime_context import account_of

from .analytics_view import shape
from .documents import resolve_document
from .images import load_images, resolve_images

ANALYTICS_DEFAULT_DAYS = 28
#: LinkedIn's share statistics only go back a rolling year; a longer window would silently under-report
ANALYTICS_MAX_DAYS = 365
RECENT_POSTS_DEFAULT = 10
RECENT_POSTS_MAX = 25
POST_ANALYTICS_MAX = 50
POST_RANKINGS = ("engagement_rate", "impressions", "clicks", "likes", "comments", "shares")
POST_RANKING_DEFAULT = "engagement_rate"
#: Per post, so ten long posts can't flood the agent's context
RECENT_POST_TEXT_MAX = 2000


async def accounts(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    del arguments, config
    connected = SocialAccountRepository().list(account_of(context))
    return {"accounts": [_describe(account) for account in connected]}


async def check(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    del config
    plans = SocialPublisher().plan(
        account_of(context), str(arguments.get("text") or ""), selection=arguments.get("accounts", "all"),
        network=_network(arguments), overrides=_overrides(arguments), image_count=len(resolve_images(arguments, context)),
        document=resolve_document(arguments, context),
    )
    return {"targets": [
        {"social_account_id": plan.account.social_account_id, "network": plan.account.network, "handle": plan.account.handle,
         "can_post": plan.ok, **({"reason": plan.reason, "detail": plan.detail} if plan.reason else {})}
        for plan in plans
    ]}


async def publish(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    del config
    document = resolve_document(arguments, context)
    request = PublishRequest(
        account_id=account_of(context), post_id=_post_id(context), text=str(arguments.get("text") or "").strip(),
        accounts=arguments.get("accounts", "all"), network=_network(arguments), overrides=_overrides(arguments),
        images=load_images(resolve_images(arguments, context)), document=document.load() if document else None,
    )
    result = await SocialPublisher().publish(request)
    if result["status"] == "failed" and context.get("orchestrator_type") == "automation":
        # An automation step fails when nothing was posted, so its error path can react (for example, email the owner)
        reasons = "; ".join(f"{target['network']}: {target.get('detail') or target['status']}" for target in result["targets"])
        raise RuntimeError(f"Nothing was posted. {reasons}")
    return result


async def recent_posts(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """The account's own newest posts, so the agent doesn't repeat itself. Read-only, so it asks no consent."""
    del config
    account, network = _account_and_network(arguments, context)
    if not network.reads_posts:
        return {"supported": False, "posts": [], "reason": f"{network.display_name} doesn't let apps read posts"}
    limit = max(1, min(int(arguments.get("limit") or RECENT_POSTS_DEFAULT), RECENT_POSTS_MAX))
    posts = await _read(account, network, lambda credentials: network.recent_posts(credentials, limit))
    return {"supported": True, "posts": [_described(post) for post in posts]}


async def post_analytics(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """How each of an account's newest posts performed, best first, so the agent can tell which worked. Read-only."""
    del config
    account, network = _account_and_network(arguments, context)
    if not isinstance(network, PostAnalyticsReader):
        return {"supported": False, "posts": [], "reason": f"{network.display_name} doesn't let apps read post analytics"}
    rank_by = str(arguments.get("rank_by") or POST_RANKING_DEFAULT)
    if rank_by not in POST_RANKINGS:
        raise ValueError(f"rank_by must be one of: {', '.join(POST_RANKINGS)}")
    limit = max(1, min(int(arguments.get("limit") or RECENT_POSTS_DEFAULT), POST_ANALYTICS_MAX))
    performed = await _read(account, network, lambda credentials: network.post_analytics(credentials, limit))
    window = _window(arguments, performed, limit)
    performed = window.posts
    # A post that didn't report the ranking metric goes last, not first
    ranked = sorted(performed, key=lambda item: (getattr(item, rank_by) is None, -(getattr(item, rank_by) or 0)))
    return {"supported": True, "ranked_by": rank_by, **window.coverage,
            "posts": [{**_described(item.post), "metrics": item.reported()} for item in ranked]}


@dataclass(frozen=True)
class PostWindow:
    """The posts that fall inside the days asked for, and whether the limit left any out."""

    posts: list[PostPerformance]
    #: Empty when no window was asked for; otherwise `covers_window`, false when the limit stopped before its start
    coverage: dict[str, bool]


def _window(arguments: dict[str, Any], performed: list[PostPerformance], limit: int) -> PostWindow:
    if not arguments.get("days"):
        return PostWindow(performed, {})
    cutoff = datetime.now(UTC) - timedelta(days=_days(arguments))
    inside = [item for item in performed if item.post.posted_at >= cutoff]
    # Newest first: if every post fetched is inside the window, older ones in it may be past the limit
    return PostWindow(inside, {"covers_window": len(performed) < limit or len(inside) < len(performed)})


def _described(post: RecentPost) -> dict[str, Any]:
    return {"posted_at": post.posted_at.isoformat(), "text": post.text[:RECENT_POST_TEXT_MAX], "url": post.url,
            "media": post.media}


def _account_and_network(arguments: dict[str, Any], context: dict[str, Any]) -> tuple[SocialAccount, SocialNetwork]:
    account = SocialAccountRepository().get(account_of(context), str(arguments.get("social_account_id") or ""))
    if account is None:
        raise ValueError("No connected social account with that social_account_id. Call accounts for the ids.")
    return account, network_for(account.network)


async def _read[T](account: SocialAccount, network: SocialNetwork, read: Callable[[dict[str, Any]], Awaitable[T]]) -> T:
    """Run a read with the account's fresh credentials; a refused sign-in marks the account for reconnecting."""
    try:
        return await read(await SocialPublisher().fresh(account, network))
    except PublishError as error:
        if error.kind == PublishErrorKind.AUTH:
            SocialAccountRepository().mark_needs_reconnect(account, str(error))
        raise ValueError(str(error)) from error


async def analytics(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """How one connected account performed, so the agent can measure what it posted. Read-only, so no consent."""
    del config
    account, network = _account_and_network(arguments, context)
    if not isinstance(network, AnalyticsReader):
        return {"supported": False, "reason": f"{network.display_name} doesn't let apps read analytics"}
    result = await _read(account, network, lambda credentials: network.analytics(credentials, _days(arguments)))
    shaped = shape(result, _metrics(arguments), bool(arguments.get("daily")))
    return {"supported": True, "network": account.network, "handle": account.handle, "days": result.days, **shaped}


def _metrics(arguments: dict[str, Any]) -> list[str] | None:
    named = arguments.get("metrics")
    if not named:
        return None
    if not isinstance(named, list) or not all(isinstance(name, str) for name in named):
        raise ValueError("metrics must be a list of metric names")
    return named


def _days(arguments: dict[str, Any]) -> int:
    try:
        requested = int(arguments.get("days") or ANALYTICS_DEFAULT_DAYS)
    except (TypeError, ValueError):
        raise ValueError("days must be a whole number of days") from None
    return max(1, min(requested, ANALYTICS_MAX_DAYS))


async def publish_preview(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """What the person approves before `publish`: the post, its images, and which accounts it goes to, or why not."""
    del config
    text = str(arguments.get("text") or "").strip()
    images = resolve_images(arguments, context)
    document = resolve_document(arguments, context)
    overrides = _overrides(arguments)
    plans = SocialPublisher().plan(
        account_of(context), text, selection=arguments.get("accounts", "all"), network=_network(arguments),
        overrides=overrides, image_count=len(images), document=document,
    )
    blocks: list[Any] = [TextBlock(label="Post", value=text, argument="text")]
    if images:
        blocks.append(ImagesBlock(items=[PreviewImage(s3_key=image.s3_key, alt_text=image.alt_text or None) for image in images]))
    if document:
        blocks.append(FieldsBlock(label="Document", items=[
            PreviewField(label="File", value=document.filename),
            *([PreviewField(label="Title", value=document.title)] if document.title else []),
        ]))
    blocks.append(TargetsBlock(items=[
        PreviewTarget(
            label=f"{network_for(plan.account.network).display_name} · {plan.account.handle}",
            will_run=plan.ok,
            reason=None if plan.ok else (plan.detail or plan.reason),
        )
        for plan in plans
    ]))
    if overrides:
        blocks.append(FieldsBlock(label="Different text for", items=[PreviewField(label=key, value=value) for key, value in overrides.items()]))
    return {"blocks": [block.model_dump() for block in blocks]}


def _post_id(context: dict[str, Any]) -> str:
    """One post per automation step, so a retried step finds what the first try did. A chat call is its own post."""
    run_id, node_id = context.get("automation_run_id"), context.get("automation_node_id")
    return str(uuid5(NAMESPACE_URL, f"social-post:{run_id}:{node_id}")) if run_id and node_id else str(uuid4())


def _network(arguments: dict[str, Any]) -> str | None:
    network = str(arguments.get("network") or "").strip().lower()
    if network:
        network_for(network)  # an unknown network is a clear error, not an empty selection
    return network or None


def _overrides(arguments: dict[str, Any]) -> dict[str, str]:
    overrides = arguments.get("overrides") or {}
    if not isinstance(overrides, dict):
        raise ValueError("overrides must be an object of text by network or social_account_id")
    return {str(key): str(value) for key, value in overrides.items()}


def _describe(account: SocialAccount) -> dict[str, Any]:
    network = network_for(account.network)
    return {
        "social_account_id": account.social_account_id,
        "network": account.network,
        "handle": account.handle,
        "status": account.effective_status().value,
        "max_characters": network.limits.max_text,
        "max_images": network.limits.max_images,
        "requires_image": network.limits.requires_image,
        "document_formats": [suffix[1:] for suffix in network.limits.documents.formats] if network.limits.documents else [],
        "reads_posts": network.reads_posts,
        "reads_analytics": isinstance(network, AnalyticsReader),
        "reads_post_analytics": isinstance(network, PostAnalyticsReader),
        **({"token_expires_at": account.token_expires_at.isoformat()} if account.token_expires_at else {}),
    }
