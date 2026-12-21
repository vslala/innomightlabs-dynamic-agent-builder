from __future__ import annotations

from typing import Annotated, Any

from fastapi import APIRouter, Body, Depends, File, Header, HTTPException, Path, Query, Request, Response, UploadFile, status
from fastapi.responses import FileResponse, JSONResponse

from src.infra_cli_runner.models import (
    BrowserRenderRequest,
    BrowserRenderResponse,
    CommandRequest,
    CommandResponse,
    DocumentParseResponse,
    EnsureHostedMCPServerRequest,
    HostedMCPPackage,
    HostedMCPServerStatus,
    FileSystemActionRequest,
    FileSystemActionResponse,
    PythonExecutionRequest,
    PythonExecutionResponse,
)
from src.infra_cli_runner.browser import BrowserRenderer, RenderError, get_browser_renderer
from src.infra_cli_runner.documents import (
    ConversionFailed,
    DoclingUnavailable,
    DocumentParser,
    DocumentTooLarge,
    UnsupportedDocument,
    get_document_parser,
)
from src.infra_cli_runner.filesystem import FileSystemOperationError, FileSystemService, get_file_system_service
from src.infra_cli_runner.media import ffmpeg as media_ffmpeg
from src.infra_cli_runner.media.compose import CompositionError
from src.infra_cli_runner.media.models import CompositionRequest, CompositionResponse, ProbeRequest, ProbeResponse
from src.infra_cli_runner.media.service import compose as compose_media
from src.infra_cli_runner.media.service import probe_media
from src.infra_cli_runner.studio.inspect import inspect_page
from src.infra_cli_runner.studio.models import (
    InspectRequest,
    InspectResponse,
    SceneRequest,
    SceneResponse,
    WalkthroughRequest,
    WalkthroughResponse,
)
from src.infra_cli_runner.studio.scenes import render_scene
from src.infra_cli_runner.studio.walkthrough import walkthrough
from src.infra_cli_runner.mcp_servers import (
    PoolFullError,
    ServerNotRunningError,
    ServerRequestTimeout,
    StdioMCPServerPool,
    UnknownPackageError,
    get_mcp_server_pool,
)
from src.infra_cli_runner.service import (
    CliRunnerService,
    CommandExecutionError,
    get_cli_runner_service,
)


router = APIRouter()


@router.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok"}


@router.post("/v1/commands", response_model=CommandResponse)
async def run_command(
    request: CommandRequest,
    service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    authorization: str | None = Header(default=None),
) -> CommandResponse:
    token = _bearer_token(authorization)
    try:
        service.validate_token(token)
        return await service.run(request)
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=str(exc)) from exc
    except CommandExecutionError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/v1/python/executions", response_model=PythonExecutionResponse)
async def run_python(
    request: PythonExecutionRequest,
    service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    authorization: str | None = Header(default=None),
) -> PythonExecutionResponse:
    token = _bearer_token(authorization)
    try:
        service.validate_token(token)
        return await service.run_python(request)
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=str(exc)) from exc
    except CommandExecutionError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/v1/filesystem/actions", response_model=FileSystemActionResponse)
async def run_filesystem_action(
    request: FileSystemActionRequest,
    service: Annotated[FileSystemService, Depends(get_file_system_service)],
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    authorization: str | None = Header(default=None),
) -> FileSystemActionResponse:
    token = _bearer_token(authorization)
    try:
        runner_service.validate_token(token)
        return service.execute(request)
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=str(exc)) from exc
    except CommandExecutionError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc


@router.get("/v1/filesystem/files")
async def download_workspace_file(
    workspace_id: Annotated[str, Query(pattern=r"^[a-f0-9]{48}$")],
    path: Annotated[str, Query(min_length=1, max_length=1024)],
    service: Annotated[FileSystemService, Depends(get_file_system_service)],
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    authorization: str | None = Header(default=None),
) -> FileResponse:
    """Streams one workspace file to the API, which turns it into an artifact."""
    _authorize(runner_service, authorization)
    try:
        return FileResponse(service.resolve_file(workspace_id, path), media_type="application/octet-stream")
    except FileSystemOperationError as exc:
        code = status.HTTP_404_NOT_FOUND if exc.code == "not_found" else status.HTTP_400_BAD_REQUEST
        raise HTTPException(status_code=code, detail=f"{exc.code}: {exc.message}") from exc


@router.put("/v1/filesystem/files")
async def upload_workspace_file(
    request: Request,
    workspace_id: Annotated[str, Query(pattern=r"^[a-f0-9]{48}$")],
    path: Annotated[str, Query(min_length=1, max_length=1024)],
    service: Annotated[FileSystemService, Depends(get_file_system_service)],
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Writes the request body to one workspace file: how the API hands a script a conversation's image."""
    _authorize(runner_service, authorization)
    declared = int(request.headers.get("content-length") or 0)
    if declared > service.workspace_quota_bytes:
        raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="workspace_quota_exceeded")
    try:
        return service.put_file(workspace_id, path, await request.body())
    except FileSystemOperationError as exc:
        code = status.HTTP_413_REQUEST_ENTITY_TOO_LARGE if exc.code == "workspace_quota_exceeded" else status.HTTP_400_BAD_REQUEST
        raise HTTPException(status_code=code, detail=f"{exc.code}: {exc.message}") from exc


ServerId = Annotated[str, Path(pattern=r"^[0-9a-f-]{36}$")]


def _authorize(runner_service: CliRunnerService, authorization: str | None) -> None:
    try:
        runner_service.validate_token(_bearer_token(authorization))
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=str(exc)) from exc
    except CommandExecutionError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc


@router.post("/v1/browser/render", response_model=BrowserRenderResponse)
async def render_page(
    request: BrowserRenderRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    renderer: Annotated[BrowserRenderer, Depends(get_browser_renderer)],
    authorization: str | None = Header(default=None),
) -> BrowserRenderResponse:
    _authorize(runner_service, authorization)
    try:
        page = await renderer.render(request.url, timeout_seconds=request.timeout_seconds, user_agent=request.user_agent)
    except RenderError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc
    return BrowserRenderResponse(final_url=page.final_url, status=page.status, html=page.html)


@router.post("/v1/browser/inspections", response_model=InspectResponse, response_model_exclude_none=True)
async def inspect_browser_page(
    request: InspectRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    renderer: Annotated[BrowserRenderer, Depends(get_browser_renderer)],
    files: Annotated[FileSystemService, Depends(get_file_system_service)],
    authorization: str | None = Header(default=None),
) -> InspectResponse:
    _authorize(runner_service, authorization)
    try:
        return await inspect_page(renderer, files, request)
    except RenderError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc
    except FileSystemOperationError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{exc.code}: {exc.message}") from exc


@router.post("/v1/browser/walkthroughs", response_model=WalkthroughResponse, response_model_exclude_none=True)
async def run_browser_walkthrough(
    request: WalkthroughRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    renderer: Annotated[BrowserRenderer, Depends(get_browser_renderer)],
    files: Annotated[FileSystemService, Depends(get_file_system_service)],
    authorization: str | None = Header(default=None),
) -> WalkthroughResponse:
    _authorize(runner_service, authorization)
    try:
        return await walkthrough(renderer, files, request)
    except RenderError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc
    except FileSystemOperationError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{exc.code}: {exc.message}") from exc


@router.post("/v1/browser/scenes", response_model=SceneResponse, response_model_exclude_none=True)
async def render_browser_scene(
    request: SceneRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    renderer: Annotated[BrowserRenderer, Depends(get_browser_renderer)],
    files: Annotated[FileSystemService, Depends(get_file_system_service)],
    authorization: str | None = Header(default=None),
) -> SceneResponse:
    _authorize(runner_service, authorization)
    try:
        return await render_scene(renderer, files, request)
    except RenderError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc
    except media_ffmpeg.MediaError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc
    except FileSystemOperationError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{exc.code}: {exc.message}") from exc


@router.post("/v1/media/compositions", response_model=CompositionResponse, response_model_exclude_none=True)
async def compose_video(
    request: CompositionRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    files: Annotated[FileSystemService, Depends(get_file_system_service)],
    authorization: str | None = Header(default=None),
) -> CompositionResponse:
    _authorize(runner_service, authorization)
    try:
        return await compose_media(files, request)
    except CompositionError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"invalid_composition: {exc}") from exc
    except FileSystemOperationError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{exc.code}: {exc.message}") from exc
    except media_ffmpeg.MediaError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc


@router.post("/v1/media/probes", response_model=ProbeResponse, response_model_exclude_none=True)
async def probe_media_file(
    request: ProbeRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    files: Annotated[FileSystemService, Depends(get_file_system_service)],
    authorization: str | None = Header(default=None),
) -> ProbeResponse:
    _authorize(runner_service, authorization)
    try:
        return await probe_media(files, request)
    except FileSystemOperationError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{exc.code}: {exc.message}") from exc
    except media_ffmpeg.MediaError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc)) from exc


@router.post("/v1/documents/parse", response_model=DocumentParseResponse)
async def parse_document(
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    parser: Annotated[DocumentParser, Depends(get_document_parser)],
    file: Annotated[UploadFile, File()],
    authorization: str | None = Header(default=None),
) -> DocumentParseResponse:
    _authorize(runner_service, authorization)
    # One byte past the limit is enough to know it is over; the rest is never read into memory.
    content = await file.read(parser.max_bytes + 1)
    try:
        return await parser.parse(file.filename or "", content)
    except UnsupportedDocument as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
    except DocumentTooLarge as exc:
        raise HTTPException(status_code=status.HTTP_413_CONTENT_TOO_LARGE, detail=str(exc)) from exc
    except ConversionFailed as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
    except DoclingUnavailable as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc


@router.get("/v1/mcp/packages", response_model=list[HostedMCPPackage])
async def list_mcp_packages(
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    pool: Annotated[StdioMCPServerPool, Depends(get_mcp_server_pool)],
    authorization: str | None = Header(default=None),
) -> list[HostedMCPPackage]:
    _authorize(runner_service, authorization)
    return pool.list_packages()


@router.put("/v1/mcp/servers/{server_id}", response_model=HostedMCPServerStatus)
async def ensure_mcp_server(
    server_id: ServerId,
    request: EnsureHostedMCPServerRequest,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    pool: Annotated[StdioMCPServerPool, Depends(get_mcp_server_pool)],
    authorization: str | None = Header(default=None),
) -> HostedMCPServerStatus:
    _authorize(runner_service, authorization)
    try:
        return await pool.ensure(server_id, request.spec, wait_seconds=request.wait_seconds)
    except UnknownPackageError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
    except PoolFullError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc


@router.get("/v1/mcp/servers/{server_id}", response_model=HostedMCPServerStatus)
async def get_mcp_server(
    server_id: ServerId,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    pool: Annotated[StdioMCPServerPool, Depends(get_mcp_server_pool)],
    authorization: str | None = Header(default=None),
) -> HostedMCPServerStatus:
    _authorize(runner_service, authorization)
    server_status = pool.status(server_id)
    if server_status is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="MCP server is not running")
    return server_status


@router.delete("/v1/mcp/servers/{server_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_mcp_server(
    server_id: ServerId,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    pool: Annotated[StdioMCPServerPool, Depends(get_mcp_server_pool)],
    authorization: str | None = Header(default=None),
) -> Response:
    _authorize(runner_service, authorization)
    await pool.delete(server_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/v1/mcp/servers/{server_id}/mcp")
async def mcp_server_facade(
    server_id: ServerId,
    runner_service: Annotated[CliRunnerService, Depends(get_cli_runner_service)],
    pool: Annotated[StdioMCPServerPool, Depends(get_mcp_server_pool)],
    message: Any = Body(...),
    authorization: str | None = Header(default=None),
) -> Response:
    """Streamable HTTP, JSON responses only, no sessions: a stateless front for one stdio process."""
    _authorize(runner_service, authorization)
    if not isinstance(message, dict):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="JSON-RPC batches are not supported")
    try:
        response = await pool.forward(server_id, message)
    except ServerNotRunningError as exc:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc)) from exc
    except ServerRequestTimeout as exc:
        raise HTTPException(status_code=status.HTTP_504_GATEWAY_TIMEOUT, detail=str(exc)) from exc
    if response is None:
        return Response(status_code=status.HTTP_202_ACCEPTED)
    return JSONResponse(response)


def _bearer_token(authorization: str | None) -> str:
    prefix = "Bearer "
    if not authorization or not authorization.startswith(prefix):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Missing bearer token")
    return authorization[len(prefix):].strip()
