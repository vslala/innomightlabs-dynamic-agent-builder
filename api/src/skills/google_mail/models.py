from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Annotated, Any, Optional

from pydantic import BaseModel, ConfigDict, Field, StringConstraints


class GoogleMailCredentials(BaseModel):
    access_token: str
    refresh_token: Optional[str] = None
    expires_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc) + timedelta(hours=1))
    scope: str = ""
    token_type: str = "Bearer"

    def is_expiring_soon(self, refresh_buffer_seconds: int = 60) -> bool:
        now = datetime.now(timezone.utc)
        return (self.expires_at - now).total_seconds() <= refresh_buffer_seconds

    def with_token_response(self, tokens: dict[str, Any]) -> "GoogleMailCredentials":
        access_token = str(tokens.get("access_token") or self.access_token).strip()
        if not access_token:
            raise ValueError("Google Mail token response missing access_token")

        expires_in = int(tokens.get("expires_in") or 3600)
        return GoogleMailCredentials(
            access_token=access_token,
            refresh_token=tokens.get("refresh_token") or self.refresh_token,
            expires_at=datetime.now(timezone.utc) + timedelta(seconds=expires_in),
            scope=tokens.get("scope") or self.scope,
            token_type=tokens.get("token_type") or self.token_type or "Bearer",
        )


LabelName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=225)]


class LabelRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    label_id: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]


class NewLabelRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: LabelName


class RenameLabelRequest(LabelRequest):
    name: LabelName
