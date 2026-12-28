"""The benchmark borrows the Codex sign-in without being able to renew it."""

import base64
import json
from datetime import datetime, timedelta, timezone

import pytest

from benchmarks.codex import codex_sign_in


def _auth_file(tmp_path, lasting: timedelta):
    claims = {"exp": int((datetime.now(timezone.utc) + lasting).timestamp())}
    token = f"header.{base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=')}.signature"
    path = tmp_path / "auth.json"
    path.write_text(json.dumps({"tokens": {"access_token": token, "refresh_token": "keep-me", "account_id": "a"}}))
    return path


def test_the_refresh_token_is_never_taken(tmp_path):
    credentials = codex_sign_in(_auth_file(tmp_path, timedelta(days=5)))

    assert "keep-me" not in credentials.values()
    assert sorted(credentials) == ["access_token", "account_id", "expires_at"]


@pytest.mark.parametrize("lasting", [timedelta(minutes=10), timedelta(hours=-9)])
def test_a_token_too_close_to_expiry_is_refused(tmp_path, lasting):
    with pytest.raises(RuntimeError, match="renew"):
        codex_sign_in(_auth_file(tmp_path, lasting))


def test_no_sign_in_says_how_to_make_one(tmp_path):
    with pytest.raises(RuntimeError, match="codex login"):
        codex_sign_in(tmp_path / "missing.json")
