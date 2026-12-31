"""Signing in with an OAuth client the person made in their own Google Cloud project.

A connector offers it by declaring `own_client` on its definition. The client is kept, encrypted, in a pending record
until Google answers, and from then on inside the connection's credentials, under `client`.
"""

from __future__ import annotations

import json

from pydantic import BaseModel, ConfigDict, Field

from src.connectors.models import ConnectorDefinition
from src.crypto import decrypt, encrypt
from src.form_models import Form, FormInput, FormInputType
from src.settings.models import ProviderSettings
from src.settings.repository import ProviderSettingsRepository


class GoogleOAuthClient(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)

    client_id: str = Field(pattern=r"^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$", max_length=200)
    client_secret: str = Field(min_length=10, max_length=200, pattern=r"^\S+$")


def _pending_record(provider_name: str) -> str:
    return f"{provider_name}Client"


def save_pending_client(
    repo: ProviderSettingsRepository, account_id: str, provider_name: str, client: GoogleOAuthClient
) -> None:
    repo.save(ProviderSettings(
        account_id=account_id, provider_name=_pending_record(provider_name),
        encrypted_credentials=encrypt(client.model_dump_json()), auth_type="oauth",
    ))


def pending_client(repo: ProviderSettingsRepository, account_id: str, provider_name: str) -> GoogleOAuthClient | None:
    stored = repo.find_by_provider(account_id, _pending_record(provider_name))
    return GoogleOAuthClient.model_validate_json(decrypt(stored.encrypted_credentials)) if stored else None


def forget_pending_client(repo: ProviderSettingsRepository, account_id: str, provider_name: str) -> None:
    repo.delete(account_id, _pending_record(provider_name))


def connected_client(repo: ProviderSettingsRepository, account_id: str, provider_name: str) -> GoogleOAuthClient | None:
    """The person's own client the connection was made with, if it was."""
    stored = repo.find_by_provider(account_id, provider_name)
    if not stored:
        return None
    try:
        client = json.loads(decrypt(stored.encrypted_credentials)).get("client")
        return GoogleOAuthClient.model_validate(client) if client else None
    except Exception:  # unreadable credentials are replaced by signing in again
        return None


def setup_form(definition: ConnectorDefinition) -> Form:
    """The two fields to paste, under the steps that produce them."""
    own_client = definition.own_client
    assert own_client is not None
    return Form(
        form_name=f"Connect {definition.display_name} with your Google client",
        submit_path=f"/connectors/{definition.connector_id}/client/start",
        instructions=f"""You do this once, in Google Cloud:

1. [Create a project](https://console.cloud.google.com/projectcreate), signed in with your Google account.
2. [Enable the {own_client.api_name}](https://console.cloud.google.com/apis/library/{own_client.api_id}) in it.
3. Create an OAuth client of type **Web application** with this authorised redirect URI:
   `{own_client.redirect_uri()}`
    - Just your own account: [create it in Personal mode](https://console.cloud.google.com/auth/overview/personal?clientType=web).
    - A company's Google Workspace: set the audience to **Internal**, then [create the client](https://console.cloud.google.com/auth/clients/create).
4. Copy the client ID and secret into the fields below.

An External app left in **Testing** signs you out after 7 days.""",
        form_inputs=[
            FormInput(input_type=FormInputType.TEXT, name="client_id", label="Client ID"),
            FormInput(input_type=FormInputType.PASSWORD, name="client_secret", label="Client secret"),
        ],
    )
