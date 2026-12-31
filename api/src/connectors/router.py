from __future__ import annotations

from dataclasses import replace
from functools import partial
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from fastapi.security import HTTPBearer
from pydantic import BaseModel, ValidationError

from src.auth.router import SkillOAuthStartResponse, _google_skill_authorize, _google_skill_oauth_flows
from src.connectors.models import ConnectorDefinition, ConnectorStatus, FilePickerError, FilePickerSession
from src.connectors.own_client import GoogleOAuthClient, setup_form
from src.connectors.service import ConnectorService, get_connector_service
from src.form_models import Form
from src.iam.dependencies import get_principal
from src.iam.principal import Principal
from src.settings.access import settings_manager

security = HTTPBearer()

router = APIRouter(
    prefix="/connectors",
    tags=["connectors"],
    dependencies=[Depends(security)],
)


class ConnectorStartRequest(BaseModel):
    return_to: str


class OwnClientStartRequest(ConnectorStartRequest):
    values: dict[str, str]


@router.get("", response_model=list[ConnectorStatus])
async def list_connectors(
    principal: Annotated[Principal, Depends(get_principal)],
    service: Annotated[ConnectorService, Depends(get_connector_service)],
) -> list[ConnectorStatus]:
    """The account's connectors and whether each is connected; any member may look."""
    return service.list_statuses(principal.account_id)


@router.get("/{connector_id}/picker", response_model=FilePickerSession)
async def get_file_picker_session(
    connector_id: str,
    response: Response,
    service: Annotated[ConnectorService, Depends(get_connector_service)],
    principal: Annotated[Principal, Depends(settings_manager)],
) -> FilePickerSession:
    """For a connector's file picker, where an admin chooses the files agents may reach."""
    try:
        session = await service.file_picker_session(principal.account_id, connector_id)
    except FilePickerError as error:
        raise HTTPException(status_code=409, detail=str(error)) from error
    response.headers["Cache-Control"] = "no-store"
    return session


def _own_client_connector(
    connector_id: str, connector_service: Annotated[ConnectorService, Depends(get_connector_service)]
) -> ConnectorDefinition:
    definition = connector_service.get_definition(connector_id)
    if definition is None or definition.own_client is None or not definition.is_available():
        raise HTTPException(status_code=404, detail="Connector not found")
    return definition


@router.get("/{connector_id}/client/form", response_model=Form)
async def get_own_client_form(
    _: Annotated[Principal, Depends(settings_manager)],
    definition: Annotated[ConnectorDefinition, Depends(_own_client_connector)],
) -> Form:
    return setup_form(definition)


@router.post("/{connector_id}/client/start", response_model=SkillOAuthStartResponse)
async def start_with_own_client(
    request: Request,
    body: OwnClientStartRequest,
    principal: Annotated[Principal, Depends(settings_manager)],
    definition: Annotated[ConnectorDefinition, Depends(_own_client_connector)],
) -> SkillOAuthStartResponse:
    """Connect for the account through the person's own Google Cloud project (admins only)."""
    user_email = getattr(request.state, "user_email", None)
    if not user_email:
        raise HTTPException(status_code=401, detail="Unauthorized")
    try:
        client = GoogleOAuthClient.model_validate(body.values)
    except ValidationError:  # the error would repeat the secret
        raise HTTPException(
            status_code=400,
            detail="Enter the client ID (it ends in .apps.googleusercontent.com) and the client secret.",
        ) from None
    flow = _google_skill_oauth_flows()[definition.connector_id]
    flow = replace(flow, create_state_session=partial(flow.create_state_session, client=client))
    return _google_skill_authorize(flow, user_email=str(user_email), account_id=principal.account_id, agent_id="",
                                   return_to=body.return_to)


@router.delete("/{connector_id}", status_code=status.HTTP_204_NO_CONTENT)
async def disconnect_connector(
    connector_id: str,
    service: Annotated[ConnectorService, Depends(get_connector_service)],
    principal: Annotated[Principal, Depends(settings_manager)],
) -> None:
    """Disconnect a Google account from the whole account (admins only). Skills that use it say it isn't connected."""
    try:
        await service.disconnect(principal.account_id, connector_id)
    except ValueError as error:
        raise HTTPException(status_code=404, detail=str(error)) from error


@router.post("/{connector_id}/start", response_model=SkillOAuthStartResponse)
async def start_connector_oauth(
    request: Request,
    connector_id: str,
    body: ConnectorStartRequest,
    service: Annotated[ConnectorService, Depends(get_connector_service)],
    principal: Annotated[Principal, Depends(settings_manager)],
) -> SkillOAuthStartResponse:
    """Connect a Google account for the whole account (admins only)."""
    user_email = getattr(request.state, "user_email", None)
    if not user_email:
        raise HTTPException(status_code=401, detail="Unauthorized")

    definition = service.get_definition(connector_id)
    if not definition:
        raise HTTPException(status_code=404, detail="Connector not found")

    flow = _google_skill_oauth_flows().get(connector_id)
    if not flow:
        raise HTTPException(status_code=400, detail="Connector does not support OAuth start")
    if not flow.is_configured():
        raise HTTPException(status_code=500, detail=f"{flow.display_name} OAuth is not configured")

    return _google_skill_authorize(flow, user_email=str(user_email), account_id=principal.account_id, agent_id="",
                                   return_to=body.return_to)
