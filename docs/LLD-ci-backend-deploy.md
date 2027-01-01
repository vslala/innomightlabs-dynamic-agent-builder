# Backend deploys from GitHub Actions

| Field | Value |
| --- | --- |
| Status | ✅ Implemented |
| Owner | vslala |
| Last reviewed | 2027-01-01 |
| Depends on | [LLD-railway-api-migration.md](../api/docs/LLD-railway-api-migration.md), [LLD-plugin-downloads-release.md](../api/docs/LLD-plugin-downloads-release.md) (the existing GitHub OIDC provider) |
| Scope | `.github/workflows/`, `scripts/`, `terraform/github_actions.tf` |
| Tracker | — |

> **Summary:** The backend deploys only from the owner's laptop, because the production values live in the
> gitignored `.envrc`. This adds a second route: a manually started GitHub Actions workflow that reads those
> values from one encrypted Parameter Store entry and runs the same `deploy_prod_railway.sh`. The local route
> stays, and each local deploy keeps the entry current.

## Implementation notes

Built and first deployed from GitHub on 2027-01-01 (`api-v1.0.46`). The code is the source of truth; where it
differs from the snippets below:

- **Releases.** After a deploy the workflow publishes a GitHub Release for the new `api-v<version>` tag, with the
  commit subjects since the previous tag that touched what Railway runs.
- **Log level.** `.envrc` now has `PROD_LOG_LEVEL=INFO`.
- **Same fingerprint on both systems.** The deploy script sorts with `LC_ALL=C`; macOS and Linux otherwise order
  the files differently, which redeploys services on every switch of route.
- **Failed service lookup.** It now ends the deploy. Before, it read as "service missing" and the script went on to
  create one. The lookup also no longer pipes into `grep -q`, which `pipefail` could report the same way.
- **Railway CLI.** The workflow downloads the release binary and checks its checksum. The npm package fetches the
  binary from an install script, which the runner's npm blocks, so the first run failed (nothing changed).
- **Hardening.** Values whose names look secret are registered with GitHub's log masking; the CLI is installed
  before the AWS credentials exist; `setup-uv` is pinned to a commit; a missing `RAILWAY_TOKEN` says so.
- **Token.** A Railway CLI login can't create a project token ("Not Authorized"), so it is made in the dashboard.
- **Upgrading the CLI.** Change the version and checksum together in the workflow.

### Rolling back

Redeploy an earlier deployment from the Railway dashboard (service → Deployments → Redeploy), or check out an
earlier `api-v<version>` tag and run the local deploy with `FORCE_DEPLOY=true`.

## Context and problem

- [`scripts/deploy_prod_railway.sh`](../scripts/deploy_prod_railway.sh) sources `.envrc`, sets the Railway
  variables of three services, uploads whatever changed and tags `api-v<version>`.
- The SPA already deploys from GitHub ([`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml)),
  with AWS access through OIDC ([`terraform/github_actions.tf`](../terraform/github_actions.tf)).
- The repository is public, so **workflow logs are public**.

## Goals and non-goals

Goals:

- Deploy the backend from GitHub, started by hand, like the SPA.
- Keep the local deploy working as it does today.
- One deploy script for both routes, and one place a person edits values (`.envrc`).

Non-goals, for now: Terraform from GitHub, deploy on push, approval gates, removing `.envrc`.

## Design

```mermaid
flowchart LR
    subgraph laptop["Laptop (route 1, as today)"]
        envrc[".envrc"]
        local["deploy_prod_railway.sh"]
        publish["publish_deploy_env.sh"]
    end
    subgraph aws["AWS"]
        param["Parameter Store<br/>/innomightlabs/prod/deploy-env"]
    end
    subgraph gha["GitHub Actions (route 2)"]
        test["API tests"]
        job["deploy_prod_railway.sh"]
    end
    railway["Railway: API, CLI runner, Ollama"]

    envrc -->|"all values"| local
    local -->|"after 'yes'"| publish
    publish -->|"values the deploy reads, encrypted"| param
    test -->|"passed"| job
    param -->|".envrc rebuilt, read-only role"| job
    local -->|"variables + source"| railway
    job -->|"variables + source, project token"| railway

    classDef new fill:#dcfce7,stroke:#166534,color:#052e16
    class publish,param,test,job new
```

Green is new. Both routes run the same deploy script.

### The parameter

One `SecureString`, `/innomightlabs/prod/deploy-env` in `us-east-1`, under the default `aws/ssm` key. Its
value is an env file of `export NAME=value` lines, gzipped and base64-encoded.

Only values that `.envrc` defines **and** the deploy script reads are included: every `PROD_*` and `SOCIAL_*`
name, plus the names the script quotes (`get_var 'JWT_SECRET'`).

| Measured on 2027-01-01 | Result |
| --- | --- |
| Whole `.envrc`, gzip + base64 | 7,748 characters: too big for a standard parameter (4,096) |
| Filtered file, gzip + base64 | 2,572 characters (77 values): fits the free standard tier |
| Railway variables from the whole `.envrc` vs the filtered file | 111 and 111, identical (checked with a fake `railway`) |

The upload runs under `env -i`, so a value exported in the local shell never becomes production's.

### Keeping it current

The local deploy uploads after the `yes` confirmation. `scripts/publish_deploy_env.sh` also runs on its own,
for changing a value without deploying. A failed upload warns and lets the local deploy continue: the local
route must not depend on the GitHub one.

### The workflow

Started with **Run workflow** on `main`, with the same version-bump choice as the SPA. Two jobs: the API tests,
then the deploy. The deploy job uses the `production-api` environment, limited to `main`.

The script runs under `env -i`. Without that, the AWS session token from the OIDC step and the runner's
`GITHUB_TOKEN` would be copied onto the production service, because the script forwards both names.

## Data model and contracts

| Where | Name | Holds |
| --- | --- | --- |
| Parameter Store | `/innomightlabs/prod/deploy-env` | Production values (encrypted) |
| GitHub environment `production-api`, secret | `AWS_ROLE_TO_ASSUME` | ARN of the new role |
| GitHub environment `production-api`, secret | `RAILWAY_TOKEN` | Railway project token for `production` |

### `scripts/publish_deploy_env.sh` (new, executable)

Run and tested in a scratch folder while writing this.

```bash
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
```

### Change to `scripts/deploy_prod_railway.sh`

After the `if [[ "$REPLY" != "yes" ]]` block:

```bash
# GitHub deploys read their values from Parameter Store; keep that copy current (docs/LLD-ci-backend-deploy.md).
if [[ "${PUBLISH_DEPLOY_ENV:-true}" == "true" ]]; then
  "$SCRIPT_DIR/publish_deploy_env.sh" ||
    echo "Warning: couldn't upload the deploy values. GitHub deploys will use the last uploaded ones." >&2
fi
```

The workflow sets `PUBLISH_DEPLOY_ENV=false`: its role can only read.

### `.github/workflows/deploy-api.yml` (new)

```yaml
name: Deploy API to Railway

on:
  workflow_dispatch:
    inputs:
      bump:
        description: "API version bump"
        type: choice
        options: [patch, minor, major]
        default: patch
      force:
        description: "Redeploy services even if unchanged"
        type: boolean
        default: false

permissions:
  contents: read

concurrency:
  group: deploy-api
  cancel-in-progress: false

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - uses: astral-sh/setup-uv@v10.4.2
      - run: uv run --frozen pytest -q
        working-directory: api
      - run: python3 -m unittest discover -s scripts -p 'test_*deploy*.py' -v

  deploy:
    needs: test
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    environment: production-api
    permissions:
      contents: write # the api-v<version> tag
      id-token: write # AWS role
    steps:
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0

      - uses: aws-actions/configure-aws-credentials@v6
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_TO_ASSUME }}
          aws-region: us-east-1

      - name: Read the production values
        run: |
          umask 077
          aws ssm get-parameter --name /innomightlabs/prod/deploy-env --with-decryption \
            --query Parameter.Value --output text | base64 -d | gunzip > .envrc

      - run: npm install -g @railway/cli@4.61.1

      - name: Deploy
        env:
          RAILWAY_TOKEN: ${{ secrets.RAILWAY_TOKEN }}
          BUMP: ${{ inputs.bump }}
          FORCE: ${{ inputs.force }}
        # A clean environment, so the runner's own tokens are never forwarded to production.
        run: |
          env -i HOME="$HOME" PATH="$PATH" RAILWAY_TOKEN="$RAILWAY_TOKEN" \
            VERSION_BUMP="$BUMP" FORCE_DEPLOY="$FORCE" PUBLISH_DEPLOY_ENV=false \
            bash scripts/deploy_prod_railway.sh < <(yes yes)
```

### Terraform, in `terraform/github_actions.tf`

The parameter itself is written by the script, so its value never enters Terraform state.

```hcl
# The GitHub API deploy (.github/workflows/deploy-api.yml) may read the one parameter holding its values.
resource "aws_iam_role" "github_actions_api_deployer" {
  name = "${var.project_name}-github-api-deployer"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github_actions.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_actions_repository}:environment:production-api"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_actions_api_deployer" {
  name = "read-deploy-env"
  role = aws_iam_role.github_actions_api_deployer.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "ssm:GetParameter"
      Resource = "arn:aws:ssm:us-east-1:${data.aws_caller_identity.current.account_id}:parameter/innomightlabs/prod/deploy-env"
    }]
  })
}

output "github_actions_api_deployer_role_arn" {
  value = aws_iam_role.github_actions_api_deployer.arn
}
```

Decryption needs no extra statement: the `aws/ssm` key's own policy allows it through Parameter Store.

### Change to `scripts/test_deploy_prod_railway.py`

The existing test runs the whole script against a fake Railway. Give it a stand-in upload, so it never touches
AWS, and cover the new step:

```python
# setUp, after the generate_tfvars.sh stand-in
self.executable(
    "scripts/publish_deploy_env.sh",
    "#!/bin/sh\necho published >> publish.log\nexit ${MOCK_PUBLISH_EXIT:-0}\n",
)

def test_deploy_uploads_the_values_for_github_unless_told_not_to(self) -> None:
    self.successful_deploy()
    self.successful_deploy(PUBLISH_DEPLOY_ENV="false")
    self.assertEqual((self.root / "publish.log").read_text(), "published\n")

def test_failed_upload_warns_and_still_deploys(self) -> None:
    result = self.successful_deploy(MOCK_PUBLISH_EXIT="1")
    self.assertIn("couldn't upload the deploy values", result.stderr)
    self.assertEqual(self.state()["uploads"], SERVICES)
```

### Two tests that can't run on a clean checkout

`api/scripts/product_report.py` and `.html` are gitignored, but their tests are committed. Skip them when the
files are absent:

```python
# api/tests/test_product_report.py, before the import from scripts.product_report
pytest.importorskip("scripts.product_report")

# api/tests/test_product_report_ui.py, after TEMPLATE
if not TEMPLATE.exists():
    pytest.skip("the product report is not in the repository", allow_module_level=True)
```

### `scripts/test_publish_deploy_env.py` (new)

It runs the helper against a fake `.envrc` and a fake `aws`, then checks that the uploaded file holds the
`PROD_*`, `SOCIAL_*` and quoted names, and no local-only or shell values, and that a value with spaces and `$`
reads back unchanged.

```python
#!/usr/bin/env python3
"""publish_deploy_env.sh uploads what .envrc defines and the deploy script reads, and nothing else."""

import base64
import gzip
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HELPER = Path(__file__).with_name("publish_deploy_env.sh")


class PublishDeployEnvTest(unittest.TestCase):
    def test_uploads_only_what_the_deploy_reads(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "scripts").mkdir()
            (root / "bin").mkdir()
            shutil.copy(HELPER, root / "scripts")
            (root / "scripts/deploy_prod_railway.sh").write_text("get_var 'JWT_SECRET'\n")
            (root / ".envrc").write_text(
                "export JWT_SECRET='a b$c'\n"
                "export PROD_API_DOMAIN=api.example.com\n"
                "export SOCIAL_X_CLIENT_ID=x\n"
                "export LOCAL_ONLY=1\n"
            )
            # A stand-in for the AWS CLI that records its arguments.
            aws = root / "bin/aws"
            aws.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/aws.args"\n')
            aws.chmod(0o755)
            shell = {"HOME": tmp, "PATH": f"{root}/bin:{os.environ['PATH']}", "PROD_FROM_SHELL": "1"}

            subprocess.run(["bash", str(root / "scripts/publish_deploy_env.sh")], env=shell, check=True)

            args = (root / "aws.args").read_text().splitlines()
            payload = gzip.decompress(base64.b64decode(args[args.index("--value") + 1])).decode()
            names = {line.removeprefix("export ").split("=")[0] for line in payload.splitlines()}
            self.assertEqual(names, {"JWT_SECRET", "PROD_API_DOMAIN", "SOCIAL_X_CLIENT_ID"})
            read_back = subprocess.run(
                ["bash", "-c", f'{payload}\nprintf %s "$JWT_SECRET"'], capture_output=True, text=True, check=True
            )
            self.assertEqual(read_back.stdout, "a b$c")


if __name__ == "__main__":
    unittest.main()
```

## Implementation map

| Area | File | Change |
| --- | --- | --- |
| Upload | `scripts/publish_deploy_env.sh` | New |
| Upload test | `scripts/test_publish_deploy_env.py` | New |
| Local deploy | `scripts/deploy_prod_railway.sh` | Calls the upload after `yes` |
| Deploy test | `scripts/test_deploy_prod_railway.py` | Stand-in upload and two cases |
| Tests | `api/tests/test_product_report*.py` | Skip without the ignored files |
| AWS | `terraform/github_actions.tf` | Role, policy, output |
| GitHub | `.github/workflows/deploy-api.yml` | New |
| Docs | [`terraform/AGENTS.md`](../terraform/AGENTS.md), [`AGENTS.md`](../AGENTS.md) | Mention the second route |

## Rollout and compatibility

1. **Before anything else**, add `PROD_LOG_LEVEL` to `.envrc`. Railway has `DEBUG` today, which comes from
   the local shell; without this a GitHub deploy sets `INFO` and the next local one sets `DEBUG` again.
2. **Token check (owner).** Create a project token for `production` in the Railway dashboard and confirm it can
   do what the script does. If it can't, stop and revisit.

   ```bash
   read -rs TOKEN   # paste the token; it stays out of shell history
   rw() { env -i HOME="$(mktemp -d)" PATH="$PATH" RAILWAY_TOKEN="$TOKEN" railway "$@"; }
   P=f71e184d-415c-40ce-886e-b8e293a568ca S="InnomightLabs API"
   rw service list --project $P --environment production --json >/dev/null && echo "service list ok"
   rw variable list --project $P --service "$S" --environment production --json >/dev/null && echo "variable list ok"
   rw variable set --project $P --service "$S" --environment production --skip-deploys TOKEN_CHECK=1 >/dev/null && echo "variable set ok"
   rw deployment list --service "$S" --environment production --json --limit 1 >/dev/null && echo "deployment list ok"
   ```

   `railway up` is proven only by the first real deploy.
3. **Upload.** Add the helper, the deploy script lines and both tests. Run `scripts/publish_deploy_env.sh`.
4. **AWS.** Add the Terraform and apply it locally.
5. **GitHub.** Create the environment and its secrets:

   ```bash
   REPO=vslala/innomightlabs-dynamic-agent-builder
   gh api -X PUT repos/$REPO/environments/production-api \
     -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
   gh api -X POST repos/$REPO/environments/production-api/deployment-branch-policies -f name=main
   gh secret set AWS_ROLE_TO_ASSUME --repo $REPO --env production-api
   gh secret set RAILWAY_TOKEN --repo $REPO --env production-api
   ```

6. **Workflow.** Merge it with the test fix and run it. The first run should leave the Railway variables
   unchanged apart from the version.

Rolling back is deleting the workflow; the local route doesn't change.

## Validation

| Check | How | State |
| --- | --- | --- |
| Filtered file gives the same Railway variables | Deploy script against a fake `railway`, both files | Done: identical |
| Upload, deploy script and lookup failures | `python3 -m unittest discover -s scripts -p 'test_*deploy*.py'` | Done: 14 pass on macOS and Linux |
| API tests | `uv run pytest`, locally and in the workflow | Done: pass on macOS and Linux |
| Project token can drive the script | First deploy | Done |
| Production after the first GitHub deploy | Health, A2A discovery, service logs, variable changes | Done: only `LOG_LEVEL`, version and fingerprints changed |
| Local route agrees with the GitHub deploy | Local script against a fake `railway` and live variables | Done: API and CLI runner unchanged |
| Workflow logs hold no secrets | Every secret value searched for in the run logs | Done: none found |

## Security

- The AWS role can read one parameter and nothing else, and only from a job in `production-api`, which only
  `main` can use.
- The parameter holds live production secrets. Anyone with IAM access to Parameter Store in this account can
  read it.
- A Railway project token can read every variable in `production`. It is an environment secret, so pull
  requests and other branches never see it.
- Logs are public. The script prints no values, and GitHub does not mask values read from Parameter Store, so
  never add `set -x` or print the file.
- `main` is not protected. With one collaborator that is acceptable; before adding another, protect `main` or
  require approval on the environment.

## Things to watch

- **GitHub deploys `main`; a local deploy ships your working tree.** A GitHub deploy after a local deploy of
  uncommitted or unpushed work rolls that work back. Push first.
- Nothing locks one route against the other. Don't run both at once.
- A value changed in `.envrc` reaches GitHub only after a local deploy or running the upload.
- macOS and Linux may sort files differently in the script's fingerprint, causing one extra redeploy when you
  switch routes.

## Alternatives and decisions

| Decision | Why | Rejected |
| --- | --- | --- |
| One parameter holding an env file | The deploy script stays as it is; no list of names to maintain | One parameter per value; a manifest of names |
| Only the values the deploy reads | Fits the free tier, and local-only secrets stay local | Uploading `.envrc` whole (needs the paid tier, with 444 characters spare) |
| Upload from the local deploy | The copy can't quietly fall behind | Uploading by hand |
| Manual start, no approval | Matches the SPA; one person deploys | Deploy on push; approval gates (can be added to the environment later) |
| Terraform stays local | Not needed to ship the backend | Plan and apply workflows |

This replaces the design of 2026-12-21 (two workflows with Terraform plan and apply, three IAM roles, a KMS
key, a separate Terraform root and approval on every run), which was more than one owner needs. The old text is
in the wiki's history.

## Related documentation

- [LLD-railway-api-migration.md](../api/docs/LLD-railway-api-migration.md)
- [LLD-plugin-downloads-release.md](../api/docs/LLD-plugin-downloads-release.md)
