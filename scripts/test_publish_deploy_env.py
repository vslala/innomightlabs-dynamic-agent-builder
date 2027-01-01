"""publish_deploy_env.sh uploads what .envrc defines and the deploy script reads, and nothing else.

Run: python3 -m unittest discover -s scripts -p 'test_*deploy*.py' -v
"""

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

            result = subprocess.run(
                ["bash", str(root / "scripts/publish_deploy_env.sh")],
                env=shell, capture_output=True, text=True, check=True,
            )

            args = (root / "aws.args").read_text().splitlines()
            payload = gzip.decompress(base64.b64decode(args[args.index("--value") + 1])).decode()
            names = {line.removeprefix("export ").split("=")[0] for line in payload.splitlines()}
            self.assertEqual(names, {"JWT_SECRET", "PROD_API_DOMAIN", "SOCIAL_X_CLIENT_ID"})
            self.assertNotIn("a b$c", result.stdout + result.stderr)
            read_back = subprocess.run(
                ["bash", "-c", f'{payload}\nprintf %s "$JWT_SECRET"'], capture_output=True, text=True, check=True
            )
            self.assertEqual(read_back.stdout, "a b$c")


if __name__ == "__main__":
    unittest.main()
