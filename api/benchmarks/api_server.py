"""Start the API under test: `python api_server.py --code <api dir> --port <port>`.

`--code` may be another checkout, so this file imports nothing from its own one. Two things differ from production:
DynamoDB is in memory (moto), so nothing reaches AWS, the API may connect to tools on 127.0.0.1, and it takes an
OAuth token directly (`/benchmark/sign-in/{provider}`), as nobody is there to sign in.
"""

import argparse
import importlib.util
import json
import os
import sys
from pathlib import Path
from types import ModuleType
from typing import Any

LOOPBACK = "127.0.0.1"


def run() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--code", type=Path, required=True, help="the `api` directory to run")
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()

    code = args.code.resolve()
    sys.path[0] = str(code)  # instead of this file's directory
    os.chdir(code)
    schema = _table_schema()

    from moto import mock_aws

    with mock_aws():
        import boto3
        import uvicorn

        boto3.client("dynamodb").create_table(TableName=os.environ["DYNAMODB_TABLE"], **schema)

        from src.common import outbound

        _allow_loopback(outbound)
        import main

        _accept_sign_ins(main.app)
        uvicorn.run(main.app, host=LOOPBACK, port=args.port, log_level="warning")


def _table_schema() -> dict[str, Any]:
    script = Path(__file__).resolve().parents[1] / "scripts" / "init_local_dynamodb.py"
    spec = importlib.util.spec_from_file_location("init_local_dynamodb", script)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    schema: dict[str, Any] = module.TABLE_SCHEMA
    return schema


def _accept_sign_ins(app: Any) -> None:
    from fastapi import Depends
    from src.crypto import encrypt
    from src.iam.dependencies import get_principal
    from src.iam.principal import Principal
    from src.settings.models import ProviderSettings
    from src.settings.repository import ProviderSettingsRepository

    @app.post("/benchmark/sign-in/{provider_name}")
    def sign_in(
        provider_name: str, credentials: dict[str, str], principal: Principal = Depends(get_principal)
    ) -> dict[str, str]:
        ProviderSettingsRepository().save(ProviderSettings(
            account_id=principal.account_id,
            provider_name=provider_name,
            encrypted_credentials=encrypt(json.dumps(credentials)),
            updated_by=principal.user_id,
            auth_type="oauth",
        ))
        return {}


def _allow_loopback(outbound: ModuleType) -> None:
    """The fake tools listen on 127.0.0.1, which the API rightly refuses in production."""
    refuse_internal_name, public_addresses = outbound.refuse_internal_name, outbound.public_addresses

    outbound.refuse_internal_name = lambda host: None if host == LOOPBACK else refuse_internal_name(host)
    outbound.public_addresses = lambda host, infos: (
        [LOOPBACK] if host == LOOPBACK else public_addresses(host, infos)
    )


if __name__ == "__main__":
    run()
