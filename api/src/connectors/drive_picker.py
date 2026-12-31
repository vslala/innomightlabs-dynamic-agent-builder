"""Google's file picker for Drive, whose sign-in reaches only the files the person creates through us or picks."""

from __future__ import annotations

import logging

import httpx

from src.auth.google_drive_oauth import GoogleDriveOAuthError, ensure_valid_google_drive_credentials
from src.config import settings
from src.connectors.models import FilePickerError, FilePickerSession
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository

log = logging.getLogger(__name__)


async def open_drive_picker(stored: ProviderSettings, repo: ProviderSettingsRepository) -> FilePickerSession:
    """The token goes to the browser, so it is only ever one limited to the files picked or created: a connection made
    with wider access has to be reconnected first."""
    try:
        credentials = await ensure_valid_google_drive_credentials(stored, repo, refresh_buffer_seconds=600)
    except (GoogleDriveOAuthError, httpx.HTTPError) as error:
        log.warning("Refreshing Drive access for the file picker failed: %s", type(error).__name__)
        raise FilePickerError("Google Drive's sign-in has expired. Reconnect it.") from error
    if credentials.scope.split() != [settings.google_drive_oauth_scopes]:
        raise FilePickerError("This connection has older, wider access. Reconnect Google Drive to choose files.")
    return FilePickerSession(
        access_token=credentials.access_token,
        api_key=settings.google_picker_api_key,
        # The Cloud project number, which starts the client id; picking grants the file to this project
        app_id=settings.google_client_id.split("-", 1)[0],
    )
