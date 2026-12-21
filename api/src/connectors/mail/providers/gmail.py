from __future__ import annotations

from src.connectors.mail.providers.base import FolderNames, ServerEndpoint
from src.connectors.mail.providers.preset import PresetProvider
from src.connectors.mail.providers.search import GmailRawSearch

PROVIDER = PresetProvider(
    key="gmail",
    display_name="Gmail",
    description="A Gmail or Google Workspace mailbox. Needs 2-step verification and an app password.",
    icon="mail",
    app_password_url="https://myaccount.google.com/apppasswords",
    auth_methods=("app_password",),
    imap=ServerEndpoint("imap.gmail.com", 993, "implicit"),
    smtp=ServerEndpoint("smtp.gmail.com", 465, "implicit"),
    # Gmail flags its folders (SPECIAL-USE), so these only matter when a name is localised and the flag is missing
    folders=FolderNames(drafts="[Gmail]/Drafts", sent="[Gmail]/Sent Mail", trash="[Gmail]/Trash", archive=None),
    search=GmailRawSearch(),
    smtp_saves_sent_copy=True,
    archive_by_leaving_inbox=True,
)
