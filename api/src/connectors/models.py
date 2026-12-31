from __future__ import annotations

from collections.abc import Callable

from pydantic import BaseModel


class ConnectorDefinition(BaseModel):
    connector_id: str
    provider_name: str
    display_name: str
    connect_path: str
    icon: str
    #: Whether signing in can work on this server; a connector that can't is not offered
    is_available: Callable[[], bool]
    #: Whether the person can hand over files with a picker (needed where sign-in reaches only chosen files)
    has_file_picker: Callable[[], bool] = lambda: False


class ConnectorStatus(BaseModel):
    connector_id: str
    provider_name: str
    display_name: str
    connected: bool
    connect_path: str
    icon: str
    has_file_picker: bool = False


class DrivePickerSession(BaseModel):
    """What Google's file picker needs in the browser."""

    access_token: str
    api_key: str
    app_id: str
