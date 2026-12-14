"""Hub settings, read once from environment variables.

Rule: secrets NEVER live in code. They arrive through environment variables
(set in the server's .env file, which is not committed to git).
"""

import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    app_version: str
    db_path: str
    # Key for encrypting shops' M-Pesa credentials (Fernet). Empty = payments disabled.
    encryption_key: str = ""
    # The address Safaricom can reach, e.g. https://xyz.trycloudflare.com (no trailing /).
    public_url: str = ""


def load_settings() -> Settings:
    return Settings(
        app_version=os.environ.get("HUB_VERSION", "0.1.0-dev"),
        db_path=os.environ.get("HUB_DB_PATH", "/data/hub.sqlite3"),
        encryption_key=os.environ.get("HUB_ENCRYPTION_KEY", ""),
        public_url=os.environ.get("HUB_PUBLIC_URL", "").rstrip("/"),
    )
