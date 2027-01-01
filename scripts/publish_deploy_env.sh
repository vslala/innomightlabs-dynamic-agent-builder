#!/usr/bin/env bash
# Uploads the values a production deploy reads to Parameter Store, for the GitHub deploy
# (docs/LLD-ci-backend-deploy.md). Only what .envrc defines and the deploy script reads goes up.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PARAMETER="/innomightlabs/prod/deploy-env"

read_by_deploy="$(grep -ohE "'[A-Z][A-Z0-9_]+'" "$PROJECT_ROOT/scripts/deploy_prod_railway.sh" | tr -d "'")"

# `env -i`: what your shell exports (LOG_LEVEL=DEBUG, say) is not production's.
deploy_env() {
  env -i HOME="$HOME" PATH="$PATH" bash -c '
    set -a
    SKIP_DEFAULT_ENV=1 source "$1/.envrc" >/dev/null
    set +a
    for name in $(compgen -e); do
      case "$name" in
        PROD_* | SOCIAL_*) ;;
        *) grep -qxF "$name" <<<"$2" || continue ;;
      esac
      printf "export %s=%q\n" "$name" "${!name}"
    done
  ' _ "$PROJECT_ROOT" "$read_by_deploy"
}

value="$(deploy_env | gzip -9n | base64 | tr -d '\n')"
if ((${#value} > 4096)); then
  echo "Error: the deploy values take ${#value} characters; a standard parameter holds 4096." >&2
  exit 1
fi

aws ssm put-parameter --region us-east-1 --name "$PARAMETER" \
  --type SecureString --overwrite --value "$value" >/dev/null
echo "Deploy values uploaded to $PARAMETER (${#value} of 4096 characters)."
