"""Importing this removes the developer's real credentials from the environment, before settings reads them.

A shell that runs the API locally holds them. Tests have written test vectors into the production Pinecone index until
it was full, and the same shell can charge cards and send email.
"""

import os

LIVE_SERVICE_VARIABLES = ("PINECONE_", "STRIPE_", "MAILJET_", "SES_", "CLI_RUNNER_", "COGNITO_", "DOWNLOADS_")

for name in [name for name in os.environ if name.startswith(LIVE_SERVICE_VARIABLES)]:
    del os.environ[name]
