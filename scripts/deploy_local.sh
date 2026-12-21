#!/usr/bin/env bash
# This script should be SOURCED, not executed
# Usage: source scripts/deploy_local.sh
# or:    . scripts/deploy_local.sh

# Detect if script is being sourced or executed
is_sourced() {
  if [[ -n "${ZSH_EVAL_CONTEXT:-}" ]]; then
    case "$ZSH_EVAL_CONTEXT" in
      *:file|*:file:*) return 0 ;;
      *) return 1 ;;
    esac
    return
  fi
  if [[ -n "${BASH_SOURCE:-}" ]]; then
    [[ "${BASH_SOURCE[0]}" != "${0}" ]]
    return
  fi
  return 1
}

if ! is_sourced; then
  echo "❌ Error: This script must be sourced, not executed."
  echo "Usage: source scripts/deploy_local.sh"
  echo "   or: . scripts/deploy_local.sh"
  exit 1
fi

# Get the script directory (works in both bash and zsh when sourced)
if [[ -n "${BASH_SOURCE:-}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
elif [[ -n "${ZSH_VERSION:-}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${(%):-%x}")" && pwd)"
else
  echo "❌ Error: Unable to determine script directory"
  return 1
fi

PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "=========================================="
echo "Setting up LOCAL development environment"
echo "=========================================="
echo ""

# Source .envrc to get all environment variables
if [[ -f "$PROJECT_ROOT/.envrc" ]]; then
  SKIP_DEFAULT_ENV=1 source "$PROJECT_ROOT/.envrc"
else
  echo "❌ Error: .envrc file not found at $PROJECT_ROOT/.envrc"
  return 1
fi

get_var() {
  local var_name="$1"
  local env_var="LOCAL_${var_name}"
  local value

  eval "value=\${$env_var:-}"

  if [[ -z "$value" ]]; then
    eval "value=\${$var_name:-}"
  fi

  printf '%s' "$value"
}

get_var_default() {
  local var_name="$1"
  local default_value="$2"
  local value
  value="$(get_var "$var_name")"
  if [[ -z "$value" ]]; then
    value="$default_value"
  fi
  printf '%s' "$value"
}

api_base_url="$(get_var 'API_BASE_URL')"
api_domain="$(get_var 'API_DOMAIN')"

if [[ -z "$api_base_url" ]]; then
  api_base_url="$api_domain"
fi

# Set environment variables from LOCAL_ prefixed variables, falling back to shared values.
export ENVIRONMENT="$(get_var_default 'ENVIRONMENT' 'local')"
export LOG_LEVEL="$(get_var_default 'LOG_LEVEL' 'DEBUG')"
export FRONTEND_URL="$(get_var_default 'FRONTEND_URL' "http://localhost:${LOCAL_SPA_PORT:-5173}")"
export AUTH_APP_URLS="$(get_var_default 'AUTH_APP_URLS' '{"bidsignal":"http://localhost:3000"}')"
export AUTH_APP_SECRETS="$(get_var_default 'AUTH_APP_SECRETS' '{"bidsignal":"local-bidsignal-secret"}')"
export API_DOMAIN="$api_domain"
export API_BASE_URL="$api_base_url"
export VITE_API_BASE_URL="$api_base_url"
export SPA_PORT="$(get_var_default 'SPA_PORT' "${LOCAL_SPA_PORT:-5173}")"
export WIDGET_CDN_DOMAIN="$(get_var 'WIDGET_CDN_DOMAIN')"
export DOWNLOADS_ARTIFACTS_BUCKET="$(get_var_default 'DOWNLOADS_ARTIFACTS_BUCKET' 'innomightlabs-artifacts')"
export DOWNLOADS_ARTIFACTS_REGION="$(get_var_default 'DOWNLOADS_ARTIFACTS_REGION' 'us-east-1')"
export DOWNLOADS_MANIFEST_KEY="$(get_var_default 'DOWNLOADS_MANIFEST_KEY' 'artifacts/plugins/manifest.json')"
export DOWNLOADS_PRESIGN_TTL_SECONDS="$(get_var_default 'DOWNLOADS_PRESIGN_TTL_SECONDS' '900')"
export GOOGLE_CLIENT_ID="$(get_var 'GOOGLE_CLIENT_ID')"
export GOOGLE_CLIENT_SECRET="$(get_var 'GOOGLE_CLIENT_SECRET')"
# Social connectors: one OAuth app per network, as SOCIAL_<APP>_CLIENT_ID / SOCIAL_<APP>_CLIENT_SECRET
export SOCIAL_OAUTH_REDIRECT_URI="$(get_var_default 'SOCIAL_OAUTH_REDIRECT_URI' "${api_base_url}/connectors/social/oauth/callback")"
while IFS= read -r social_app; do
  [[ -n "$social_app" ]] || continue
  export "${social_app}_CLIENT_ID=$(get_var "${social_app}_CLIENT_ID")"
  export "${social_app}_CLIENT_SECRET=$(get_var "${social_app}_CLIENT_SECRET")"
done < <(compgen -A variable | sed -nE 's/^(LOCAL_)?(SOCIAL_[A-Z0-9_]+)_CLIENT_ID$/\2/p' | sort -u)
export SOCIAL_FACEBOOK_LOGIN_CONFIG_ID="$(get_var_default 'SOCIAL_FACEBOOK_LOGIN_CONFIG_ID' '')"
export SOCIAL_META_GRAPH_VERSION="$(get_var_default 'SOCIAL_META_GRAPH_VERSION' 'v26.0')"
export SOCIAL_MEDIA_URL_TTL_SECONDS="$(get_var_default 'SOCIAL_MEDIA_URL_TTL_SECONDS' '3600')"
# Meta fetches Threads and Instagram images from this base: localhost is unreachable, so set a tunnel URL
export SOCIAL_MEDIA_BASE_URL="$(get_var_default 'SOCIAL_MEDIA_BASE_URL' "${api_base_url}")"
export SOCIAL_PUBLISH_TIMEOUT_SECONDS="$(get_var_default 'SOCIAL_PUBLISH_TIMEOUT_SECONDS' '120')"
export MAIL_SOCKET_TIMEOUT_SECONDS="$(get_var_default 'MAIL_SOCKET_TIMEOUT_SECONDS' '20')"
export MAIL_MAX_FETCH_BYTES="$(get_var_default 'MAIL_MAX_FETCH_BYTES' '2000000')"
export MAIL_PROVIDERS_DISABLED="$(get_var_default 'MAIL_PROVIDERS_DISABLED' '')"
export JWT_SECRET="$(get_var 'JWT_SECRET')"
export COGNITO_DOMAIN_PREFIX="$(get_var 'COGNITO_DOMAIN_PREFIX')"
export COGNITO_DOMAIN="$(get_var_default 'COGNITO_DOMAIN' "$(get_var 'COGNITO_DOMAIN_URL')")"
export COGNITO_CLIENT_ID="$(get_var 'COGNITO_CLIENT_ID')"
export COGNITO_CLIENT_SECRET="$(get_var 'COGNITO_CLIENT_SECRET')"
export COGNITO_CALLBACK_URLS="$(get_var 'COGNITO_CALLBACK_URLS')"
export COGNITO_LOGOUT_URLS="$(get_var 'COGNITO_LOGOUT_URLS')"
export COGNITO_REDIRECT_URI="$(get_var_default 'COGNITO_REDIRECT_URI' "${api_base_url}/auth/callback/cognito")"
export OPENAI_OAUTH_CLIENT_ID="$(get_var 'OPENAI_OAUTH_CLIENT_ID')"
export OPENAI_OAUTH_SCOPES="$(get_var 'OPENAI_OAUTH_SCOPES')"
export OPENAI_OAUTH_ID_TOKEN_ADD_ORGANIZATIONS="$(get_var 'OPENAI_OAUTH_ID_TOKEN_ADD_ORGANIZATIONS')"
export OPENAI_OAUTH_CODEX_CLI_SIMPLIFIED_FLOW="$(get_var 'OPENAI_OAUTH_CODEX_CLI_SIMPLIFIED_FLOW')"
export OPENAI_OAUTH_ORIGINATOR="$(get_var 'OPENAI_OAUTH_ORIGINATOR')"
export OPENAI_OAUTH_REDIRECT_URI="$(get_var_default 'OPENAI_OAUTH_REDIRECT_URI' "${api_base_url}/auth/openai")"
export OPENAI_OAUTH_RESPONSES_URL="$(get_var_default 'OPENAI_OAUTH_RESPONSES_URL' 'https://chatgpt.com/backend-api/codex/responses')"
export OPENAI_MODELS="$(get_var 'OPENAI_MODELS')"
export SUPERUSER_EMAILS="$(get_var 'SUPERUSER_EMAILS')"
export STRIPE_SECRET_KEY="$(get_var 'STRIPE_SECRET_KEY')"
export STRIPE_PUBLISHABLE_KEY="$(get_var 'STRIPE_PUBLISHABLE_KEY')"
# Locally this is the Stripe CLI's secret (LOCAL_STRIPE_WEBHOOK_SECRET in .envrc, from `stripe listen --print-secret`),
# not a dashboard endpoint's: Stripe can't reach localhost, so forward events with
#   stripe listen --forward-to localhost:1455/payments/stripe/webhook   (1455 is the port the API runs on)
export STRIPE_WEBHOOK_SECRET="$(get_var 'STRIPE_WEBHOOK_SECRET')"
export SES_DOMAIN="$(get_var 'SES_DOMAIN')"
export SES_FROM_EMAIL="$(get_var 'SES_FROM_EMAIL')"
export SES_REPLY_TO_EMAIL="$(get_var 'SES_REPLY_TO_EMAIL')"
export SES_VERIFICATION_EMAIL="$(get_var 'SES_VERIFICATION_EMAIL')"
export MAILJET_API_KEY="$(get_var 'MAILJET_API_KEY')"
export MAILJET_SECRET_KEY="$(get_var 'MAILJET_SECRET_KEY')"
export GITHUB_TOKEN="$(get_var 'GITHUB_TOKEN')"

# Also export common variables used by the local API.
export AWS_REGION_NAME="$(get_var_default 'AWS_REGION_NAME' "${DEV_AWS_REGION_NAME:-eu-west-2}")"
export AWS_DEFAULT_REGION="$AWS_REGION_NAME"
export AWS_REGION="$AWS_REGION_NAME"
export AWS_PROFILE="$(get_var 'AWS_PROFILE')"
export DYNAMODB_ENDPOINT="$(get_var_default 'DYNAMODB_ENDPOINT' 'http://localhost:8001')"
export DYNAMODB_TABLE="${LOCAL_DYNAMODB_TABLE:-dynamic-agent-builder-local}"
export ANTHROPIC_API_KEY="$(get_var 'ANTHROPIC_API_KEY')"
export PINECONE_API_KEY="${LOCAL_PINECONE_API_KEY:-pclocal}"
export PINECONE_HOST="${LOCAL_PINECONE_HOST:-http://localhost:5081}"
export PINECONE_INDEX="${LOCAL_PINECONE_INDEX:-local-knowledge}"
export EMBEDDING_BACKEND="${LOCAL_EMBEDDING_BACKEND:-ollama}"
export EMBEDDING_DIMENSION="${LOCAL_EMBEDDING_DIMENSION:-1024}"
export OLLAMA_BASE_URL="${LOCAL_OLLAMA_BASE_URL:-http://localhost:11434}"
export OLLAMA_EMBEDDING_MODEL="${LOCAL_OLLAMA_EMBEDDING_MODEL:-qwen3-embedding:0.6b}"
export OLLAMA_TIMEOUT_SECONDS="${LOCAL_OLLAMA_TIMEOUT_SECONDS:-120}"
export PRICING_CONFIG_PATH="$(get_var_default 'PRICING_CONFIG_PATH' './api/src/payments/pricing_config.json')"
export STRIPE_CURRENCY="$(get_var_default 'STRIPE_CURRENCY' 'usd')"
export STRIPE_PRICE_STARTER_MONTHLY="$(get_var 'STRIPE_PRICE_STARTER_MONTHLY')"
export STRIPE_PRICE_STARTER_ANNUAL="$(get_var 'STRIPE_PRICE_STARTER_ANNUAL')"
export STRIPE_PRICE_PRO_MONTHLY="$(get_var 'STRIPE_PRICE_PRO_MONTHLY')"
export STRIPE_PRICE_PRO_ANNUAL="$(get_var 'STRIPE_PRICE_PRO_ANNUAL')"
export SKILLS_STORE_BACKEND="$(get_var_default 'SKILLS_STORE_BACKEND' 'local')"
export SKILLS_BUCKET_NAME="$(get_var_default 'SKILLS_BUCKET_NAME' './docs')"
export CLI_RUNNER_BASE_URL="$(get_var_default 'CLI_RUNNER_BASE_URL' "http://localhost:${LOCAL_CLI_RUNNER_PORT:-8002}")"
export CLI_RUNNER_SHARED_TOKEN="$(get_var_default 'CLI_RUNNER_SHARED_TOKEN' 'local-cli-runner-token')"
export CLI_RUNNER_TIMEOUT_SECONDS="$(get_var_default 'CLI_RUNNER_TIMEOUT_SECONDS' '30')"
export BROWSER_STUDIO_TIMEOUT_SECONDS="$(get_var_default 'BROWSER_STUDIO_TIMEOUT_SECONDS' '330')"
export CLI_RUNNER_MAX_TIMEOUT_SECONDS="$(get_var_default 'CLI_RUNNER_MAX_TIMEOUT_SECONDS' '120')"
export CRAWLER_BROWSER_FALLBACK="$(get_var_default 'CRAWLER_BROWSER_FALLBACK' 'true')"

echo "✅ Environment variables set for LOCAL development"
echo ""
echo "Key variables:"
echo "  ENVIRONMENT: $ENVIRONMENT"
echo "  FRONTEND_URL: $FRONTEND_URL"
echo "  API_DOMAIN: $API_DOMAIN"
echo "  AWS_REGION: $AWS_REGION"
echo "  EMBEDDING_BACKEND: $EMBEDDING_BACKEND"
echo "  PINECONE_HOST: $PINECONE_HOST"
echo "  OLLAMA_BASE_URL: $OLLAMA_BASE_URL"
echo "  CLI_RUNNER_BASE_URL: $CLI_RUNNER_BASE_URL"
echo "  CRAWLER_BROWSER_FALLBACK: $CRAWLER_BROWSER_FALLBACK"
echo "  DOWNLOADS_ARTIFACTS_BUCKET: $DOWNLOADS_ARTIFACTS_BUCKET"
echo "  DOWNLOADS_ARTIFACTS_REGION: $DOWNLOADS_ARTIFACTS_REGION"
echo ""
echo "You can now run: cd api && uv run uvicorn main:app --reload"
