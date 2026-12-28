"""The Codex CLI's ChatGPT sign-in, so the benchmark can run on a subscription.

Only the access token is taken, never the refresh token: each trial stores its own copy, and a copy that renewed
itself would use up the CLI's refresh token and sign you out.
"""

import base64
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path

AUTH_PATH = Path.home() / ".codex" / "auth.json"
#: A token with less than this left could expire partway through a run
MIN_VALIDITY = timedelta(hours=1)


def codex_sign_in(path: Path = AUTH_PATH) -> dict[str, str]:
    """Credentials for the `OpenAI` (OAuth) provider."""
    tokens = (json.loads(path.read_text()).get("tokens") or {}) if path.exists() else {}
    if not tokens.get("access_token"):
        raise RuntimeError(f"No ChatGPT sign-in in {path}: run `codex login`")
    expires_at = _expiry(tokens["access_token"])
    if expires_at - datetime.now(timezone.utc) < MIN_VALIDITY:
        raise RuntimeError("The Codex sign-in has expired or is about to: use `codex` once to renew it")
    return {
        "access_token": tokens["access_token"],
        "account_id": tokens.get("account_id") or "",
        "expires_at": expires_at.isoformat(),
    }


def _expiry(token: str) -> datetime:
    claims = token.split(".")[1]
    decoded = json.loads(base64.urlsafe_b64decode(claims + "=" * (-len(claims) % 4)))
    return datetime.fromtimestamp(decoded["exp"], timezone.utc)
