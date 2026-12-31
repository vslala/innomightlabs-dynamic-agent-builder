from __future__ import annotations

from collections.abc import Awaitable, Callable

from pydantic import BaseModel

from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository


class FilePickerError(Exception):
    """Why files can't be chosen right now, in words for the person."""


class FilePickerSession(BaseModel):
    """What Google's file picker needs in the browser."""

    access_token: str
    api_key: str
    app_id: str


class FilePicker(BaseModel):
    """For a sign-in that reaches only chosen files: how the person hands them over."""

    is_available: Callable[[], bool]
    open_session: Callable[[ProviderSettings, ProviderSettingsRepository], Awaitable[FilePickerSession]]


class OwnClientSignIn(BaseModel):
    """Signing in with the person's own OAuth client, for access ours doesn't ask for (`own_client.py`)."""

    #: The Google API their project has to enable, by name and by id
    api_name: str
    api_id: str
    redirect_uri: Callable[[], str]
    #: The catalog card: what each kind of connection gives, and the button for our own sign-in
    summary: str
    summary_in_use: str
    plain_sign_in_label: str


class ConnectorDefinition(BaseModel):
    connector_id: str
    provider_name: str
    display_name: str
    connect_path: str
    icon: str
    #: Whether signing in can work on this server; a connector that can't is not offered
    is_available: Callable[[], bool]
    file_picker: FilePicker | None = None
    own_client: OwnClientSignIn | None = None


class OwnClientStatus(BaseModel):
    in_use: bool
    summary: str
    plain_sign_in_label: str


class ConnectorStatus(BaseModel):
    connector_id: str
    provider_name: str
    display_name: str
    connected: bool
    connect_path: str
    icon: str
    has_file_picker: bool = False
    #: Set when the person can also sign in with their own OAuth client
    own_client: OwnClientStatus | None = None
