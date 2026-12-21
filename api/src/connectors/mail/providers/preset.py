"""A provider whose servers are known: its settings are constants, so adding one is data, not code."""

from __future__ import annotations

from dataclasses import dataclass

from src.connectors.mail.providers.base import FolderNames, SearchDialect, ServerEndpoint
from src.form_models import FormInput, FormInputType


@dataclass(frozen=True)
class PresetProvider:
    key: str
    display_name: str
    description: str
    icon: str
    app_password_url: str | None
    auth_methods: tuple[str, ...]
    imap: ServerEndpoint
    smtp: ServerEndpoint
    folders: FolderNames
    search: SearchDialect
    smtp_saves_sent_copy: bool
    archive_by_leaving_inbox: bool

    def form(self) -> list[FormInput]:
        return [
            FormInput(
                input_type=FormInputType.TEXT, name="address", label="Email address",
                attr={"placeholder": "you@example.com", "type": "email"},
            ),
            FormInput(
                input_type=FormInputType.PASSWORD, name="password", label="App password",
                attr={
                    "secret": "true",
                    "help_text": (
                        f"Create one at {self.app_password_url}. It is not your normal password."
                        if self.app_password_url else "An app password, not your normal password."
                    ),
                },
            ),
            FormInput(
                input_type=FormInputType.TEXT, name="display_name", label="Name (optional)",
                attr={"optional": "true", "placeholder": "Work inbox"},
            ),
        ]

    def username_for(self, address: str) -> str:
        return address
