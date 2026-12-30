"""
Application settings with configuration validation.

Required configuration must be set via environment variables.
The application will fail fast on startup if required config is missing.
"""

import os
import re
import json
import logging
from pathlib import Path
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Optional

log = logging.getLogger(__name__)

#: The Codex CLI release the model catalog request claims to be (see openai_codex_client_version).
DEFAULT_OPENAI_CODEX_CLIENT_VERSION = "0.159.3"

#: Offered only when the live Codex model catalog can't be read; normally the list
#: comes from that catalog (see OpenAICatalog in src/llm/providers/openai/catalog.py).
DEFAULT_OPENAI_MODELS = [
    "gpt-6-astra",
    "gpt-6-sol",
    "gpt-6-luna",
    "gpt-5.6-sol",
    "gpt-5.6-terra",
    "gpt-5.6-luna",
]

#: Offered only when xAI's model listings can't be read (checked against docs.x.ai on 2026-11-12); normally the lists
#: come from `/v1/language-models` and `/v1/image-generation-models` (see GrokCatalog).
#: Offered only when the OpenAI API's `/v1/models` can't be read; normally its `gpt-image-*` models are listed.
DEFAULT_OPENAI_API_IMAGE_MODELS = ["gpt-image-2"]
DEFAULT_GROK_MODELS = ["grok-4.7", "grok-4.6", "grok-4.5"]
DEFAULT_GROK_IMAGE_MODELS = ["grok-imagine-image-2.0"]

# The platform OAuth app requests no sensitive/restricted Google scopes, so users never see an unverified-app
# warning. Drive uses per-file access; Gmail goes through the IMAP/SMTP mail connector instead of Gmail OAuth.
GOOGLE_DRIVE_OAUTH_SCOPES = "https://www.googleapis.com/auth/drive.file"
_REMOVED_GOOGLE_SCOPES = {
    "https://www.googleapis.com/auth/drive",
    "https://www.googleapis.com/auth/gmail.modify",
    "https://www.googleapis.com/auth/adwords",
}


def google_oauth_scopes(value: str, default: str = "") -> str:
    """Drop scopes removed from the platform consent screen, even if an old deploy env still sets them."""
    scopes = [scope for scope in value.split() if scope not in _REMOVED_GOOGLE_SCOPES]
    return " ".join(scopes) or default


class ConfigValidationError(Exception):
    """Raised when required configuration is missing or invalid."""

    def __init__(self, missing_vars: list[str], feature: Optional[str] = None):
        self.missing_vars = missing_vars
        self.feature = feature
        if feature:
            message = f"Missing required configuration for {feature}: {', '.join(missing_vars)}"
        else:
            message = f"Missing required configuration: {', '.join(missing_vars)}"
        super().__init__(message)

    def to_public_message(self) -> str:
        """Return a human-readable error message safe to show to API clients."""
        return str(self)



@dataclass(frozen=True)
class SocialAppCredentials:
    """The OAuth app InnomightLabs registered with a social network."""

    client_id: str
    client_secret: str


def social_apps_from_env(env: Mapping[str, str]) -> dict[str, SocialAppCredentials]:
    """Every `SOCIAL_<APP>_CLIENT_ID` / `SOCIAL_<APP>_CLIENT_SECRET` pair, by lower-cased app name (`linked_in`).

    A network is plugged in by setting its pair; nothing here names a network. A pair without an id is ignored."""
    apps: dict[str, SocialAppCredentials] = {}
    for name, client_id in env.items():
        match = re.fullmatch(r"SOCIAL_([A-Z0-9_]+)_CLIENT_ID", name)
        if match and client_id.strip():
            apps[match.group(1).lower()] = SocialAppCredentials(
                client_id=client_id.strip(),
                client_secret=env.get(f"SOCIAL_{match.group(1)}_CLIENT_SECRET", "").strip(),
            )
    return apps


@dataclass
class Settings:
    """Application settings loaded from environment variables."""

    # Core settings (always required)
    environment: str
    dynamodb_table: str
    aws_region: str
    frontend_url: str
    api_base_url: str
    jwt_secret: str
    jwt_algorithm: str = "HS256"
    jwt_expiration_hours: int = 24 * 7

    # Static widget assets (widget.js, embed.js, embed/app.*). Point at a local
    # server (e.g. `yarn preview:embed` -> http://localhost:4174) to develop the embed.
    widget_cdn_url: str = "https://cdn.innomightlabs.com"

    # Background job dispatch
    async_job_backend: str = "local"
    async_job_lambda_name: str = ""
    account_deletion_lambda_name: str = ""

    # Scheduler
    scheduler_backend: str = "in_app"
    scheduler_runtime_enabled: bool = True
    # Throttles unforced liveness pings only; forced per-page progress writes always go through.
    crawl_job_heartbeat_interval_seconds: int = 60

    # Dream framework
    dream_enabled: bool = True
    dream_default_cron: str = "0 3 * * *"
    dream_backfill_days: int = 30
    dream_soft_sessions_per_run: int = 25
    dream_soft_chunks_per_run: int = 120
    dream_soft_actions_per_run: int = 40
    dream_min_confidence: float = 0.75
    dream_message_page_size: int = 200
    dream_chunk_max_words: int = 6000
    dream_window_overlap_words: int = 100
    # A DynamoDB lease prevents the same agent's Dream pass running concurrently
    # across scheduler reloads or multiple API processes.
    dream_run_lease_seconds: int = 15 * 60
    # A periodic sweep that fails any DreamRun still `running` whose lease is
    # gone (worker died without releasing it) — mirrors the crawl-job reaper.
    dream_run_reaper_interval_seconds: int = 5 * 60
    # A stall (inactivity) timeout for a single streaming planner call: it resets on every
    # event, so an actively-streaming response is never cut off, only a provider that goes
    # quiet mid-stream (connection kept open, nothing arriving) trips it.
    dream_planner_timeout_seconds: int = 150
    crawl_job_stale_timeout_seconds: int = 15 * 60
    #: A crawled page that comes back with HTML and no text is rendered in the CLI runner's browser.
    crawler_browser_fallback: bool = False
    crawler_browser_timeout_seconds: int = 20
    #: How long a Docling read in the CLI runner may take (`documents/parsers.py`). Without a runner, only text, HTML
    #: and a PDF's own text layer can be read.
    document_parser_timeout_seconds: int = 300
    #: Uploaded documents and their parsed output (docs/LLD-documents.md).
    documents_bucket: str = "innomightlabs-documents"
    documents_region: str = "us-east-1"
    document_max_bytes: int = 25 * 1024 * 1024
    #: A worker holds a document this long; a lapsed lease is put back by the reaper, up to document_max_attempts.
    document_lease_seconds: int = 10 * 60
    document_max_attempts: int = 3
    document_reaper_interval_seconds: int = 5 * 60
    #: How often conversation uploads never sent with a message are looked for (they are removed after a day).
    unsent_document_sweep_interval_seconds: int = 60 * 60
    #: How often runs past their account's retention are deleted, and the most one sweep deletes.
    automation_run_retention_sweep_interval_seconds: int = 60 * 60
    automation_run_retention_max_deletions_per_sweep: int = 500
    crawl_job_reaper_interval_seconds: int = 5 * 60
    #: A blueprint apply not saved for this long was interrupted; the reaper puts back what it did.
    blueprint_apply_stale_timeout_seconds: int = 15 * 60
    blueprint_apply_reaper_interval_seconds: int = 5 * 60
    #: The deployed API version (MAJOR.MINOR.PATCH), set by scripts/deploy_prod_railway.sh; "dev" outside a deploy.
    app_version: str = "dev"
    #: How often the scheduler starts the automations waiting on newly captured leads (see leads/events.py).
    lead_event_dispatch_interval_seconds: int = 5
    # One chat turn keeps running after the browser leaves; these bound how long a
    # turn orphaned by a process restart can sit in `running` before the reaper
    # fails it. Deliberately not a wall-clock budget on the turn itself — see
    # api/docs/LLD-async-chat-turns.md.
    chat_turn_heartbeat_interval_seconds: int = 30
    chat_turn_stale_timeout_seconds: int = 5 * 60
    chat_turn_reaper_interval_seconds: int = 5 * 60
    tool_job_reaper_interval_seconds: int = 5 * 60
    chat_turn_transcript_grace_seconds: int = 120
    # Action consent. See docs/LLD-action-consent.md.
    #: How long a consent card in a chat can still be approved.
    consent_decision_window_hours: int = 24
    #: An approved call still running after this died with its process; its card says the outcome is unknown.
    consent_running_stale_seconds: int = 10 * 60
    # Widget guest sessions: email-only visitors whose chat is archived, emailed and deleted when
    # their session ends. See docs/LLD-widget-guest-sessions.md.
    #: Guest session length when the agent's session timeout is 0 (no timeout).
    widget_guest_default_session_minutes: int = 60
    #: Hard cap on one guest identity, however active it is.
    widget_guest_max_lifetime_hours: int = 24
    widget_guest_sweep_interval_seconds: int = 120
    widget_guest_sweep_batch: int = 100

    # Shared accounts. See docs/LLD-shared-accounts-and-iam.md.
    #: Members' resolved permissions kept in-process, keyed by (account, member, authz_version).
    authz_cache_size: int = 1024
    account_invite_expiry_days: int = 7
    account_invite_pending_limit: int = 50
    account_invite_rate_limit: int = 20
    account_invite_rate_window_seconds: int = 3600
    invitation_preview_rate_limit: int = 30
    invitation_preview_rate_window_seconds: int = 60
    widget_guest_email_dns_timeout_seconds: int = 3
    widget_guest_transcript_attempts: int = 3
    widget_guest_transcript_max_chars: int = 100000
    #: Guest starts per IP per window.
    widget_guest_start_limit: int = 5
    widget_guest_start_window_seconds: int = 600
    #: Guest starts (and so transcripts) per email address per day.
    widget_guest_email_daily_limit: int = 5
    #: Messages per guest per window.
    widget_guest_message_limit: int = 30
    widget_guest_message_window_seconds: int = 3600
    #: Guest messages per widget key per day.
    widget_guest_daily_message_limit: int = 500
    widget_guest_max_message_chars: int = 2000
    # Solution blueprints. See docs/LLD-solution-blueprints.md.
    blueprint_max_resources: int = 20
    blueprint_max_bytes: int = 64 * 1024
    #: Blueprint applies per user per hour.
    blueprint_apply_limit: int = 10
    #: The iframe widget loader that embed snippets point at.
    embed_loader_url: str = "https://cdn.innomightlabs.com/embed.js"
    #: Turns a book page Ila opens stays in her prompt, the turn it's opened in included.
    ila_page_retention_turns: int = 3
    mcp_oauth_redirect_uri: str = ""
    #: Social connectors (docs/LLD-social-cross-posting.md): one callback for every network, and the OAuth apps by
    #: network. Adding a network adds env vars, not fields.
    social_oauth_redirect_uri: str = ""
    social_apps: dict[str, SocialAppCredentials] = field(default_factory=dict)
    #: Facebook Login for Business (docs/LLD-meta-social-networks.md): the Login configuration whose permissions the
    #: Facebook dialog asks for. Empty sends `scope` instead, which only app-role testers can use.
    social_facebook_login_config_id: str = ""
    #: The Graph API version Facebook and Instagram calls go to (Threads has its own, v1.0)
    social_meta_graph_version: str = "v26.0"
    #: Threads and Instagram fetch a post's images from a signed URL on this API, which stops working after this long
    social_media_url_ttl_seconds: int = 3600
    #: The base of those URLs; Meta can't reach localhost, so local runs point it at a tunnel
    social_media_base_url: str = ""
    #: How long publishing waits for Threads or Instagram to process a post's media
    social_publish_timeout_seconds: int = 120
    #: Mail connector (docs/LLD-mail-imap-smtp-connector.md): the longest one IMAP or SMTP socket operation waits
    mail_socket_timeout_seconds: int = 20
    #: The most of one message a `read` downloads; a larger one is fetched in part and reported as cut short
    mail_max_fetch_bytes: int = 2_000_000
    #: Comma-separated provider keys to hide, to switch off a provider that changed its rules without a deploy
    mail_providers_disabled: str = ""
    cli_runner_base_url: str = ""
    cli_runner_shared_token: str = ""
    cli_runner_timeout_seconds: int = 30
    #: The longest the Browser Studio skill waits on one runner call (a recording or a composition); each call waits only
    #: as long as its own work can take.
    browser_studio_timeout_seconds: int = 330

    # DynamoDB endpoint (optional, for local development)
    dynamodb_endpoint: Optional[str] = None

    # Google OAuth (required for authentication)
    google_client_id: str = ""
    google_client_secret: str = ""
    google_redirect_uri: str = ""
    google_drive_redirect_uri: str = ""
    google_drive_oauth_scopes: str = GOOGLE_DRIVE_OAUTH_SCOPES
    google_mail_redirect_uri: str = ""
    google_mail_oauth_scopes: str = ""  # Gmail OAuth is off; mail uses IMAP/SMTP
    google_ads_redirect_uri: str = ""
    google_ads_oauth_scopes: str = ""  # Platform Ads OAuth is off; MCP Ads uses the user's own client
    # Minor releases (v25.1, v25.2, ...) keep the major-version REST path.
    google_ads_api_version: str = "v25"
    openai_oauth_client_id: str = ""
    openai_oauth_scopes: str = "openid profile email offline_access"
    openai_models: list[str] = field(default_factory=lambda: DEFAULT_OPENAI_MODELS.copy())
    openai_api_image_models: list[str] = field(default_factory=lambda: DEFAULT_OPENAI_API_IMAGE_MODELS.copy())
    grok_models: list[str] = field(default_factory=lambda: DEFAULT_GROK_MODELS.copy())
    grok_image_models: list[str] = field(default_factory=lambda: DEFAULT_GROK_IMAGE_MODELS.copy())
    openai_oauth_id_token_add_organizations: bool = False
    openai_oauth_codex_cli_simplified_flow: bool = False
    openai_oauth_originator: str = ""
    openai_oauth_redirect_uri: str = ""
    openai_oauth_responses_url: str = "https://chatgpt.com/backend-api/codex/responses"
    #: Sent as `client_version` when reading the Codex model catalog, which hides
    #: models newer than the client asking. Track a recent Codex CLI release.
    openai_codex_client_version: str = DEFAULT_OPENAI_CODEX_CLIENT_VERSION

    # Pinecone Vector Store (required for knowledge base features)
    pinecone_api_key: str = ""
    pinecone_host: str = ""
    pinecone_index: str = ""

    # Embeddings
    embedding_backend: str = "bedrock"
    embedding_dimension: int = 1024
    bedrock_embedding_model: str = "amazon.titan-embed-text-v2:0"
    bedrock_embedding_dimension: int = 1024
    ollama_base_url: str = "http://localhost:11434"
    ollama_embedding_model: str = "qwen3-embedding:0.6b"
    ollama_timeout_seconds: float = 120.0

    # Feature flags
    _validated_features: set = field(default_factory=set)
    superuser_emails: list[str] = field(default_factory=list)

    # Stripe (optional; only required for billing features)
    stripe_secret_key: str = ""
    stripe_publishable_key: str = ""
    stripe_webhook_secret: str = ""
    stripe_price_starter_monthly: str = ""
    stripe_price_starter_annual: str = ""
    stripe_price_pro_monthly: str = ""
    stripe_price_pro_annual: str = ""

    # Other products that share this login. Each is a registered client: it has a frontend base URL
    # ({app name: URL}) and a secret ({app name: secret}) for the token endpoints its backend calls.
    auth_app_urls: dict[str, str] = field(default_factory=dict)
    auth_app_secrets: dict[str, str] = field(default_factory=dict)
    auth_app_access_token_minutes: int = 60
    auth_refresh_token_days: int = 30
    # The store apps (iOS/Android): their URL scheme, e.g. com.innomightlabs.app. Empty turns native
    # sign-in and app return links off. Their owner access tokens are short; a per-device refresh token renews them.
    native_app_scheme: str = ""
    native_access_token_minutes: int = 60

    # Cognito Hosted UI (optional; for native email/password)
    cognito_domain: str = ""
    cognito_client_id: str = ""
    cognito_client_secret: str = ""
    cognito_redirect_uri: str = ""

    # SES (optional; for outbound email) - DEPRECATED: Use Mailjet instead
    ses_from_email: str = ""
    ses_reply_to_email: str = ""

    # Mailjet (optional; for outbound email)
    mailjet_api_key: str = ""
    mailjet_secret_key: str = ""

    # GitHub (optional; for issue creation from contact form)
    github_token: str = ""

    # Downloads artifacts (optional; required for downloads API)
    downloads_artifacts_bucket: str = "innomightlabs-artifacts"
    downloads_artifacts_region: str = "us-east-1"
    downloads_manifest_key: str = "artifacts/plugins/manifest.json"
    downloads_presign_ttl_seconds: int = 900
    conversation_media_bucket: str = "innomightlabs-conversations-meta"
    conversation_media_region: str = "us-east-1"
    conversation_media_presign_ttl_seconds: int = 900
    # Image input and the read_image tool. See docs/LLD-image-input-and-read-image-tool.md.
    vision_max_image_bytes: int = 5 * 1024 * 1024
    vision_max_images_per_message: int = 4
    #: Uploads are downscaled to this on the longest side, which also keeps multi-image requests under provider limits.
    vision_max_edge_px: int = 2000
    #: Decompression-bomb guard: images with more pixels than this are refused before decoding.
    vision_max_pixels: int = 40_000_000
    vision_max_concurrency: int = 4
    vision_call_timeout_seconds: int = 60
    vision_tool_timeout_seconds: int = 120
    #: An uploaded image nobody sent is deleted after this long. Keep it at 24 or under: the media bucket's
    #: lifecycle rule (terraform/conversation_media.tf) deletes unsent images after a day.
    vision_pending_upload_ttl_hours: int = 24
    #: /v1/models lists no modalities, so OpenAI API-key models are matched by family.
    openai_api_vision_model_prefixes: list[str] = field(
        default_factory=lambda: ["gpt-4o", "gpt-4.1", "gpt-5", "gpt-6", "o3", "o4"]
    )
    widget_image_uploads_per_visitor_hour: int = 20
    widget_image_uploads_per_key_day: int = 500
    #: Files visitors upload into lead forms (src/leads/files.py)
    widget_lead_file_uploads_per_visitor_hour: int = 10
    widget_lead_file_uploads_per_key_day: int = 200
    api_image_uploads_per_key_day: int = 1000
    a2a_supported_protocols: list[str] = field(default_factory=lambda: ["JSONRPC", "HTTP+JSON"])
    a2a_primary_protocol: str = "JSONRPC"
    a2a_oauth_access_token_ttl_seconds: int = 3600

    def validate_core(self) -> None:
        """
        Validate core configuration required for the app to start.

        Raises:
            ConfigValidationError: If required config is missing
        """
        missing = []

        if not self.dynamodb_table:
            missing.append("DYNAMODB_TABLE")
        if not self.aws_region:
            missing.append("AWS_REGION_NAME")
        if not self.jwt_secret or self.jwt_secret == "dev-secret-change-in-production":
            if self.environment != "dev":
                missing.append("JWT_SECRET")

        # "mobile" names the store apps (auth/apps.py NATIVE_APP); a partner app can't take it.
        if "mobile" in self.auth_app_urls or "mobile" in self.auth_app_secrets:
            missing.append('AUTH_APP_URLS/AUTH_APP_SECRETS without the reserved app name "mobile"')

        if missing:
            raise ConfigValidationError(missing, "core application")

    def validate_google_oauth(self) -> None:
        """
        Validate Google OAuth configuration.

        Raises:
            ConfigValidationError: If required config is missing
        """
        if "google_oauth" in self._validated_features:
            return

        missing = []
        if not self.google_client_id:
            missing.append("GOOGLE_CLIENT_ID")
        if not self.google_client_secret:
            missing.append("GOOGLE_CLIENT_SECRET")

        if missing:
            raise ConfigValidationError(missing, "Google OAuth")

        self._validated_features.add("google_oauth")

    def validate_pinecone(self) -> None:
        """Validate Pinecone configuration for knowledge base features."""
        if "pinecone" in self._validated_features:
            return

        missing = []
        if not self.pinecone_api_key:
            missing.append("PINECONE_API_KEY")
        if not self.pinecone_host:
            missing.append("PINECONE_HOST")
        if not self.pinecone_index:
            missing.append("PINECONE_INDEX")

        if missing:
            raise ConfigValidationError(missing, "Pinecone vector store")

        self._validated_features.add("pinecone")

    def require_pinecone(self) -> None:
        """Fail with a single consistent exception when Pinecone isn't configured."""
        self.validate_pinecone()

    def is_pinecone_configured(self) -> bool:
        """Check if Pinecone is fully configured without raising an error."""
        return bool(
            self.pinecone_api_key
            and self.pinecone_host
            and self.pinecone_index
        )

    def is_google_oauth_configured(self) -> bool:
        """Check if Google OAuth is fully configured without raising an error."""
        return bool(
            self.google_client_id
            and self.google_client_secret
        )

    def is_google_drive_oauth_configured(self) -> bool:
        """Check if Google Drive OAuth is fully configured without raising an error."""
        return bool(
            self.google_client_id
            and self.google_client_secret
            and self.google_drive_redirect_uri
            and self.google_drive_oauth_scopes
        )

    def is_google_mail_oauth_configured(self) -> bool:
        """Check if Google Mail OAuth is fully configured without raising an error."""
        return bool(
            self.google_client_id
            and self.google_client_secret
            and self.google_mail_redirect_uri
            and self.google_mail_oauth_scopes
        )

    def is_google_ads_oauth_configured(self) -> bool:
        """Check if Google Ads OAuth is fully configured without raising an error."""
        return bool(
            self.google_client_id
            and self.google_client_secret
            and self.google_ads_redirect_uri
            and self.google_ads_oauth_scopes
        )

    def social_app(self, app: str) -> Optional[SocialAppCredentials]:
        """The OAuth app registered with a social network, or None when its env vars are unset."""
        return self.social_apps.get(app)

    def is_openai_oauth_configured(self) -> bool:
        """Check if OpenAI OAuth is configured."""
        return bool(self.openai_oauth_client_id)

    def is_superuser_email(self, email: str | None) -> bool:
        """Check if email belongs to a configured superuser."""
        if not email:
            return False
        normalized = email.strip().lower()
        if not normalized:
            return False
        return normalized in set(self.superuser_emails)

    @classmethod
    def from_env(cls) -> "Settings":
        """
        Load settings from environment variables.

        Returns:
            Settings instance with values from environment
        """
        environment = os.getenv("ENVIRONMENT", "dev")
        api_base_url = os.getenv("API_BASE_URL", "http://localhost:8000")

        # Load Google OAuth credentials
        google_client_id = ""
        google_client_secret = ""

        # Try to load from JSON file (local dev only)
        if environment == "dev":
            credentials_patterns = [
                Path(__file__).parent.parent.parent.parent.parent / "client_secret*.json",
            ]

            for pattern in credentials_patterns:
                for cred_file in pattern.parent.glob(pattern.name):
                    try:
                        with open(cred_file) as f:
                            creds = json.load(f)
                            web_creds = creds.get("web", {})
                            google_client_id = web_creds.get("client_id", "")
                            google_client_secret = web_creds.get("client_secret", "")
                            break
                    except Exception as e:
                        log.warning(f"Failed to load credentials from {cred_file}: {e}")

        # Override with env vars if present (Lambda/production)
        google_client_id = os.getenv("GOOGLE_CLIENT_ID", google_client_id)
        google_client_secret = os.getenv("GOOGLE_CLIENT_SECRET", google_client_secret)
        openai_oauth_client_id = os.getenv("OPENAI_OAUTH_CLIENT_ID", "")

        def positive_env_int(name: str, default: int) -> int:
            value = int(os.getenv(name, str(default)))
            if value < 1:
                raise ValueError(f"{name} must be positive")
            return value

        def env_bool(name: str, default: bool = False) -> bool:
            value = os.getenv(name)
            if value is None:
                return default
            return value.strip().lower() in {"1", "true", "yes", "on"}

        def parse_env_list(name: str, default: list[str]) -> list[str]:
            raw = os.getenv(name, "")
            if not raw:
                return default

            text = raw.strip()
            if text.startswith("["):
                try:
                    parsed = json.loads(text)
                    if isinstance(parsed, list):
                        return [str(item).strip() for item in parsed if str(item).strip()]
                except Exception:
                    pass

            return [part.strip() for part in text.split(",") if part.strip()]

        def parse_env_json_map(name: str) -> dict[str, str]:
            raw = os.getenv(name, "").strip()
            if not raw:
                return {}
            parsed = json.loads(raw)
            if not isinstance(parsed, dict):
                raise ValueError(f"{name} must be a JSON object of app name to value")
            return {str(key): str(value) for key, value in parsed.items()}

        def parse_env_email_list(name: str, default: list[str]) -> list[str]:
            values = parse_env_list(name, default)
            normalized = [value.strip().lower() for value in values if value and value.strip()]
            # Preserve order while removing duplicates
            return list(dict.fromkeys(normalized))

        embedding_dimension = int(
            os.getenv(
                "EMBEDDING_DIMENSION",
                os.getenv("BEDROCK_EMBEDDING_DIMENSION", "1024"),
            )
        )

        return cls(
            environment=environment,
            dynamodb_table=os.getenv("DYNAMODB_TABLE", "dynamic-agent-builder-main" if environment == "dev" else ""),
            aws_region=os.getenv("AWS_REGION_NAME", "eu-west-2"),
            dynamodb_endpoint=os.getenv("DYNAMODB_ENDPOINT"),
            frontend_url=os.getenv("FRONTEND_URL", "http://localhost:5173" if environment == "dev" else ""),
            api_base_url=api_base_url,
            widget_cdn_url=os.getenv("WIDGET_CDN_URL", "https://cdn.innomightlabs.com").rstrip("/"),
            jwt_secret=os.getenv("JWT_SECRET", "dev-secret-change-in-production" if environment == "dev" else ""),
            async_job_backend=os.getenv(
                "ASYNC_JOB_BACKEND",
                "lambda" if os.getenv("AWS_LAMBDA_FUNCTION_NAME") else "local",
            ).strip().lower(),
            async_job_lambda_name=os.getenv(
                "ASYNC_JOB_LAMBDA_NAME",
                os.getenv("AWS_LAMBDA_FUNCTION_NAME", ""),
            ),
            account_deletion_lambda_name=os.getenv("ACCOUNT_DELETION_LAMBDA_NAME", ""),
            scheduler_backend=os.getenv("SCHEDULER_BACKEND", "in_app").strip().lower(),
            scheduler_runtime_enabled=os.getenv("SCHEDULER_RUNTIME_ENABLED", "true").strip().lower()
            not in {"0", "false", "no"},
            crawl_job_heartbeat_interval_seconds=int(
                os.getenv("CRAWL_JOB_HEARTBEAT_INTERVAL_SECONDS", "60")
            ),
            dream_enabled=env_bool("DREAM_ENABLED", True),
            dream_default_cron=os.getenv("DREAM_DEFAULT_CRON", "0 3 * * *"),
            dream_backfill_days=int(os.getenv("DREAM_BACKFILL_DAYS", "30")),
            dream_soft_sessions_per_run=int(os.getenv("DREAM_SOFT_SESSIONS_PER_RUN", "25")),
            dream_soft_chunks_per_run=int(os.getenv("DREAM_SOFT_CHUNKS_PER_RUN", "120")),
            dream_soft_actions_per_run=int(os.getenv("DREAM_SOFT_ACTIONS_PER_RUN", "40")),
            dream_min_confidence=float(os.getenv("DREAM_MIN_CONFIDENCE", "0.75")),
            widget_guest_default_session_minutes=int(os.getenv("WIDGET_GUEST_DEFAULT_SESSION_MINUTES", "60")),
            widget_guest_max_lifetime_hours=int(os.getenv("WIDGET_GUEST_MAX_LIFETIME_HOURS", "24")),
            widget_guest_sweep_interval_seconds=int(os.getenv("WIDGET_GUEST_SWEEP_INTERVAL_SECONDS", "120")),
            widget_guest_sweep_batch=int(os.getenv("WIDGET_GUEST_SWEEP_BATCH", "100")),
            authz_cache_size=int(os.getenv("AUTHZ_CACHE_SIZE", "1024")),
            account_invite_expiry_days=positive_env_int("ACCOUNT_INVITE_EXPIRY_DAYS", 7),
            account_invite_pending_limit=positive_env_int("ACCOUNT_INVITE_PENDING_LIMIT", 50),
            account_invite_rate_limit=positive_env_int("ACCOUNT_INVITE_RATE_LIMIT", 20),
            account_invite_rate_window_seconds=positive_env_int("ACCOUNT_INVITE_RATE_WINDOW_SECONDS", 3600),
            invitation_preview_rate_limit=positive_env_int("INVITATION_PREVIEW_RATE_LIMIT", 30),
            invitation_preview_rate_window_seconds=positive_env_int("INVITATION_PREVIEW_RATE_WINDOW_SECONDS", 60),
            widget_guest_email_dns_timeout_seconds=int(os.getenv("WIDGET_GUEST_EMAIL_DNS_TIMEOUT_SECONDS", "3")),
            widget_guest_transcript_attempts=int(os.getenv("WIDGET_GUEST_TRANSCRIPT_ATTEMPTS", "3")),
            widget_guest_transcript_max_chars=int(os.getenv("WIDGET_GUEST_TRANSCRIPT_MAX_CHARS", "100000")),
            widget_guest_start_limit=int(os.getenv("WIDGET_GUEST_START_LIMIT", "5")),
            widget_guest_start_window_seconds=int(os.getenv("WIDGET_GUEST_START_WINDOW_SECONDS", "600")),
            widget_guest_email_daily_limit=int(os.getenv("WIDGET_GUEST_EMAIL_DAILY_LIMIT", "5")),
            widget_guest_message_limit=int(os.getenv("WIDGET_GUEST_MESSAGE_LIMIT", "30")),
            widget_guest_message_window_seconds=int(os.getenv("WIDGET_GUEST_MESSAGE_WINDOW_SECONDS", "3600")),
            widget_guest_daily_message_limit=int(os.getenv("WIDGET_GUEST_DAILY_MESSAGE_LIMIT", "500")),
            blueprint_max_resources=int(os.getenv("BLUEPRINT_MAX_RESOURCES", "20")),
            blueprint_max_bytes=int(os.getenv("BLUEPRINT_MAX_BYTES", str(64 * 1024))),
            blueprint_apply_limit=int(os.getenv("BLUEPRINT_APPLY_LIMIT", "10")),
            embed_loader_url=os.getenv("EMBED_LOADER_URL", "https://cdn.innomightlabs.com/embed.js"),
            ila_page_retention_turns=int(os.getenv("ILA_PAGE_RETENTION_TURNS", "3")),
            widget_guest_max_message_chars=int(os.getenv("WIDGET_GUEST_MAX_MESSAGE_CHARS", "2000")),
            dream_message_page_size=int(os.getenv("DREAM_MESSAGE_PAGE_SIZE", "200")),
            dream_chunk_max_words=int(os.getenv("DREAM_CHUNK_MAX_WORDS", "6000")),
            dream_window_overlap_words=int(os.getenv("DREAM_WINDOW_OVERLAP_WORDS", "100")),
            crawl_job_stale_timeout_seconds=int(
                os.getenv("CRAWL_JOB_STALE_TIMEOUT_SECONDS", "900")
            ),
            crawler_browser_fallback=os.getenv("CRAWLER_BROWSER_FALLBACK", "false").lower() == "true",
            crawler_browser_timeout_seconds=int(os.getenv("CRAWLER_BROWSER_TIMEOUT_SECONDS", "20")),
            document_parser_timeout_seconds=int(os.getenv("DOCUMENT_PARSER_TIMEOUT_SECONDS", "300")),
            documents_bucket=os.getenv("DOCUMENTS_BUCKET", "innomightlabs-documents"),
            documents_region=os.getenv("DOCUMENTS_REGION", "us-east-1"),
            document_max_bytes=int(os.getenv("DOCUMENT_MAX_BYTES", str(25 * 1024 * 1024))),
            document_lease_seconds=int(os.getenv("DOCUMENT_LEASE_SECONDS", "600")),
            document_max_attempts=int(os.getenv("DOCUMENT_MAX_ATTEMPTS", "3")),
            document_reaper_interval_seconds=int(os.getenv("DOCUMENT_REAPER_INTERVAL_SECONDS", "300")),
            unsent_document_sweep_interval_seconds=int(os.getenv("UNSENT_DOCUMENT_SWEEP_INTERVAL_SECONDS", "3600")),
            automation_run_retention_sweep_interval_seconds=int(
                os.getenv("AUTOMATION_RUN_RETENTION_SWEEP_INTERVAL_SECONDS", "3600")
            ),
            automation_run_retention_max_deletions_per_sweep=int(
                os.getenv("AUTOMATION_RUN_RETENTION_MAX_DELETIONS_PER_SWEEP", "500")
            ),
            crawl_job_reaper_interval_seconds=int(
                os.getenv("CRAWL_JOB_REAPER_INTERVAL_SECONDS", "300")
            ),
            blueprint_apply_stale_timeout_seconds=int(
                os.getenv("BLUEPRINT_APPLY_STALE_TIMEOUT_SECONDS", "900")
            ),
            blueprint_apply_reaper_interval_seconds=int(
                os.getenv("BLUEPRINT_APPLY_REAPER_INTERVAL_SECONDS", "300")
            ),
            app_version=os.getenv("APP_VERSION", "dev"),
            lead_event_dispatch_interval_seconds=positive_env_int("LEAD_EVENT_DISPATCH_INTERVAL_SECONDS", 5),
            mcp_oauth_redirect_uri=os.getenv(
                "MCP_OAUTH_REDIRECT_URI",
                f"{api_base_url}/connectors/mcp/oauth/callback",
            ),
            social_oauth_redirect_uri=os.getenv(
                "SOCIAL_OAUTH_REDIRECT_URI",
                f"{api_base_url}/connectors/social/oauth/callback",
            ),
            social_apps=social_apps_from_env(os.environ),
            social_facebook_login_config_id=os.getenv("SOCIAL_FACEBOOK_LOGIN_CONFIG_ID", "").strip(),
            social_meta_graph_version=os.getenv("SOCIAL_META_GRAPH_VERSION", "v26.0").strip() or "v26.0",
            social_media_url_ttl_seconds=int(os.getenv("SOCIAL_MEDIA_URL_TTL_SECONDS", "3600")),
            social_media_base_url=os.getenv("SOCIAL_MEDIA_BASE_URL", "").strip() or api_base_url,
            social_publish_timeout_seconds=int(os.getenv("SOCIAL_PUBLISH_TIMEOUT_SECONDS", "120")),
            mail_socket_timeout_seconds=positive_env_int("MAIL_SOCKET_TIMEOUT_SECONDS", 20),
            mail_max_fetch_bytes=positive_env_int("MAIL_MAX_FETCH_BYTES", 2_000_000),
            mail_providers_disabled=os.getenv("MAIL_PROVIDERS_DISABLED", "").strip(),
            cli_runner_base_url=os.getenv("CLI_RUNNER_BASE_URL", ""),
            cli_runner_shared_token=os.getenv("CLI_RUNNER_SHARED_TOKEN", ""),
            cli_runner_timeout_seconds=int(os.getenv("CLI_RUNNER_TIMEOUT_SECONDS", "30")),
            browser_studio_timeout_seconds=int(os.getenv("BROWSER_STUDIO_TIMEOUT_SECONDS", "330")),
            google_client_id=google_client_id,
            google_client_secret=google_client_secret,
            google_redirect_uri=f"{api_base_url}/auth/callback",
            google_drive_redirect_uri=os.getenv("GOOGLE_DRIVE_REDIRECT_URI", f"{api_base_url}/auth/google-drive/callback"),
            google_drive_oauth_scopes=google_oauth_scopes(
                os.getenv("GOOGLE_DRIVE_OAUTH_SCOPES", ""), GOOGLE_DRIVE_OAUTH_SCOPES
            ),
            google_mail_redirect_uri=os.getenv("GOOGLE_MAIL_REDIRECT_URI", f"{api_base_url}/auth/google-mail/callback"),
            google_mail_oauth_scopes=google_oauth_scopes(os.getenv("GOOGLE_MAIL_OAUTH_SCOPES", "")),
            google_ads_redirect_uri=os.getenv("GOOGLE_ADS_REDIRECT_URI", f"{api_base_url}/auth/google-ads/callback"),
            google_ads_oauth_scopes=google_oauth_scopes(os.getenv("GOOGLE_ADS_OAUTH_SCOPES", "")),
            google_ads_api_version=os.getenv("GOOGLE_ADS_API_VERSION", "v25"),
            openai_oauth_client_id=openai_oauth_client_id,
            openai_oauth_scopes=os.getenv("OPENAI_OAUTH_SCOPES", "openid profile email offline_access"),
            openai_models=parse_env_list(
                "OPENAI_MODELS",
                DEFAULT_OPENAI_MODELS,
            ),
            openai_api_image_models=parse_env_list("OPENAI_API_IMAGE_MODELS", DEFAULT_OPENAI_API_IMAGE_MODELS),
            grok_models=parse_env_list("GROK_MODELS", DEFAULT_GROK_MODELS),
            grok_image_models=parse_env_list("GROK_IMAGE_MODELS", DEFAULT_GROK_IMAGE_MODELS),
            openai_oauth_id_token_add_organizations=env_bool("OPENAI_OAUTH_ID_TOKEN_ADD_ORGANIZATIONS"),
            openai_oauth_codex_cli_simplified_flow=env_bool("OPENAI_OAUTH_CODEX_CLI_SIMPLIFIED_FLOW"),
            openai_oauth_originator=os.getenv("OPENAI_OAUTH_ORIGINATOR", ""),
            openai_oauth_redirect_uri=os.getenv("OPENAI_OAUTH_REDIRECT_URI", f"{api_base_url}/auth/openai"),
            openai_oauth_responses_url=os.getenv(
                "OPENAI_OAUTH_RESPONSES_URL",
                "https://chatgpt.com/backend-api/codex/responses",
            ),
            openai_codex_client_version=os.getenv("OPENAI_CODEX_CLIENT_VERSION", DEFAULT_OPENAI_CODEX_CLIENT_VERSION),
            superuser_emails=parse_env_email_list("SUPERUSER_EMAILS", []),
            # Pinecone - no defaults, must be explicitly configured
            pinecone_api_key=os.getenv("PINECONE_API_KEY", ""),
            pinecone_host=os.getenv("PINECONE_HOST", ""),
            pinecone_index=os.getenv("PINECONE_INDEX", ""),
            # Embeddings
            embedding_backend=os.getenv("EMBEDDING_BACKEND", "bedrock").strip().lower(),
            embedding_dimension=embedding_dimension,
            bedrock_embedding_model=os.getenv("BEDROCK_EMBEDDING_MODEL", "amazon.titan-embed-text-v2:0"),
            bedrock_embedding_dimension=embedding_dimension,
            ollama_base_url=os.getenv("OLLAMA_BASE_URL", "http://localhost:11434"),
            ollama_embedding_model=os.getenv(
                "OLLAMA_EMBEDDING_MODEL",
                "qwen3-embedding:0.6b",
            ),
            ollama_timeout_seconds=float(os.getenv("OLLAMA_TIMEOUT_SECONDS", "120")),
            # Stripe - optional, used for billing
            stripe_secret_key=os.getenv("STRIPE_SECRET_KEY", ""),
            stripe_publishable_key=os.getenv("STRIPE_PUBLISHABLE_KEY", ""),
            stripe_webhook_secret=os.getenv("STRIPE_WEBHOOK_SECRET", ""),
            stripe_price_starter_monthly=os.getenv("STRIPE_PRICE_STARTER_MONTHLY", ""),
            stripe_price_starter_annual=os.getenv("STRIPE_PRICE_STARTER_ANNUAL", ""),
            stripe_price_pro_monthly=os.getenv("STRIPE_PRICE_PRO_MONTHLY", ""),
            stripe_price_pro_annual=os.getenv("STRIPE_PRICE_PRO_ANNUAL", ""),
            auth_app_urls=parse_env_json_map("AUTH_APP_URLS"),
            auth_app_secrets=parse_env_json_map("AUTH_APP_SECRETS"),
            auth_app_access_token_minutes=int(os.getenv("AUTH_APP_ACCESS_TOKEN_MINUTES", "60")),
            auth_refresh_token_days=int(os.getenv("AUTH_REFRESH_TOKEN_DAYS", "30")),
            native_app_scheme=os.getenv("NATIVE_APP_SCHEME", ""),
            native_access_token_minutes=positive_env_int("NATIVE_ACCESS_TOKEN_MINUTES", 60),
            # Cognito Hosted UI
            cognito_domain=os.getenv("COGNITO_DOMAIN", ""),
            cognito_client_id=os.getenv("COGNITO_CLIENT_ID", ""),
            cognito_client_secret=os.getenv("COGNITO_CLIENT_SECRET", ""),
            cognito_redirect_uri=os.getenv("COGNITO_REDIRECT_URI", f"{api_base_url}/auth/callback/cognito"),
            # SES - DEPRECATED: Use Mailjet instead
            ses_from_email=os.getenv("SES_FROM_EMAIL", ""),
            ses_reply_to_email=os.getenv("SES_REPLY_TO_EMAIL", ""),
            # Mailjet
            mailjet_api_key=os.getenv("MAILJET_API_KEY", ""),
            mailjet_secret_key=os.getenv("MAILJET_SECRET_KEY", ""),
            # GitHub
            github_token=os.getenv("GITHUB_TOKEN", ""),
            # Downloads artifacts
            downloads_artifacts_bucket=os.getenv("DOWNLOADS_ARTIFACTS_BUCKET", "innomightlabs-artifacts"),
            downloads_artifacts_region=os.getenv("DOWNLOADS_ARTIFACTS_REGION", "us-east-1"),
            downloads_manifest_key=os.getenv("DOWNLOADS_MANIFEST_KEY", "artifacts/plugins/manifest.json"),
            downloads_presign_ttl_seconds=int(os.getenv("DOWNLOADS_PRESIGN_TTL_SECONDS", "900")),
            conversation_media_bucket=os.getenv("CONVERSATION_MEDIA_BUCKET", "innomightlabs-conversations-meta"),
            conversation_media_region=os.getenv("CONVERSATION_MEDIA_REGION", "us-east-1"),
            conversation_media_presign_ttl_seconds=int(os.getenv("CONVERSATION_MEDIA_PRESIGN_TTL_SECONDS", "900")),
            vision_max_image_bytes=positive_env_int("VISION_MAX_IMAGE_BYTES", 5 * 1024 * 1024),
            vision_max_images_per_message=positive_env_int("VISION_MAX_IMAGES_PER_MESSAGE", 4),
            vision_max_edge_px=positive_env_int("VISION_MAX_EDGE_PX", 2000),
            vision_max_pixels=positive_env_int("VISION_MAX_PIXELS", 40_000_000),
            vision_max_concurrency=positive_env_int("VISION_MAX_CONCURRENCY", 4),
            vision_call_timeout_seconds=positive_env_int("VISION_CALL_TIMEOUT_SECONDS", 60),
            vision_tool_timeout_seconds=positive_env_int("VISION_TOOL_TIMEOUT_SECONDS", 120),
            vision_pending_upload_ttl_hours=positive_env_int("VISION_PENDING_UPLOAD_TTL_HOURS", 24),
            openai_api_vision_model_prefixes=parse_env_list(
                "OPENAI_API_VISION_MODEL_PREFIXES", ["gpt-4o", "gpt-4.1", "gpt-5", "gpt-6", "o3", "o4"]
            ),
            widget_image_uploads_per_visitor_hour=positive_env_int("WIDGET_IMAGE_UPLOADS_PER_VISITOR_HOUR", 20),
            widget_image_uploads_per_key_day=positive_env_int("WIDGET_IMAGE_UPLOADS_PER_KEY_DAY", 500),
            widget_lead_file_uploads_per_visitor_hour=positive_env_int("WIDGET_LEAD_FILE_UPLOADS_PER_VISITOR_HOUR", 10),
            widget_lead_file_uploads_per_key_day=positive_env_int("WIDGET_LEAD_FILE_UPLOADS_PER_KEY_DAY", 200),
            api_image_uploads_per_key_day=positive_env_int("API_IMAGE_UPLOADS_PER_KEY_DAY", 1000),
            a2a_supported_protocols=_normalize_a2a_protocols(
                parse_env_list("A2A_SUPPORTED_PROTOCOLS", ["JSONRPC", "HTTP+JSON"])
            ),
            a2a_primary_protocol=_normalize_a2a_protocol(
                os.getenv("A2A_PRIMARY_PROTOCOL", "JSONRPC")
            ),
            a2a_oauth_access_token_ttl_seconds=int(
                os.getenv("A2A_OAUTH_ACCESS_TOKEN_TTL_SECONDS", "3600")
            ),
        )


def _normalize_a2a_protocols(values: list[str]) -> list[str]:
    protocols = [_normalize_a2a_protocol(value) for value in values]
    supported = [protocol for protocol in protocols if protocol in {"JSONRPC", "HTTP+JSON"}]
    return list(dict.fromkeys(supported)) or ["JSONRPC"]


def _normalize_a2a_protocol(value: str) -> str:
    normalized = value.strip().upper().replace("_", "-")
    if normalized in {"JSON-RPC", "JSONRPC", "JSON RPC"}:
        return "JSONRPC"
    if normalized in {"HTTP+JSON", "HTTP JSON", "HTTP-JSON", "REST"}:
        return "HTTP+JSON"
    return normalized


# Global settings instance
settings = Settings.from_env()
