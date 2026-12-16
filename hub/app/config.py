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
    # Firebase Cloud Messaging. The key is a PATH to the service-account JSON file (the JSON
    # itself never goes in env vars or git). Empty file = pushes are only logged.
    fcm_project_id: str = ""
    fcm_service_account_file: str = ""
    # Contact address shown on the public privacy policy page (/privacy). Kept out of git.
    privacy_contact_email: str = ""
    # Ed25519 private key (base64) that signs shop licences. Empty = licences not available.
    licence_signing_key: str = ""
    # Lets the app create shops by itself (POST /v1/signup). For testing; off by default.
    open_signup: bool = False
    # Sign-up with a code sent to the owner's email (POST /v1/signup/start + /verify).
    email_signup: bool = False
    # How email is sent: "smtp", "log" (test Hubs only) or "" (no email). See app/mailer.py.
    email_backend: str = ""
    smtp_host: str = ""
    smtp_port: int = 587
    smtp_user: str = ""
    smtp_password: str = ""
    smtp_from: str = ""


def _real(value: str) -> str:
    """Placeholders copied from .env.example (like <FCM_PROJECT_ID>) count as unset."""
    return "" if value.startswith("<") else value


def _flag(name: str) -> bool:
    return os.environ.get(name, "").strip().lower() in ("1", "true", "yes")


def load_settings() -> Settings:
    return Settings(
        app_version=os.environ.get("HUB_VERSION", "0.1.0-dev"),
        db_path=os.environ.get("HUB_DB_PATH", "/data/hub.sqlite3"),
        encryption_key=os.environ.get("HUB_ENCRYPTION_KEY", ""),
        public_url=os.environ.get("HUB_PUBLIC_URL", "").rstrip("/"),
        fcm_project_id=_real(os.environ.get("FCM_PROJECT_ID", "")),
        fcm_service_account_file=_real(os.environ.get("FCM_SERVICE_ACCOUNT_FILE", "")),
        privacy_contact_email=_real(os.environ.get("PRIVACY_CONTACT_EMAIL", "")),
        licence_signing_key=_real(os.environ.get("HUB_LICENCE_SIGNING_KEY", "")),
        open_signup=_flag("HUB_OPEN_SIGNUP"),
        email_signup=_flag("HUB_EMAIL_SIGNUP"),
        email_backend=os.environ.get("HUB_EMAIL_BACKEND", "").strip().lower(),
        smtp_host=_real(os.environ.get("HUB_SMTP_HOST", "")),
        smtp_port=int(os.environ.get("HUB_SMTP_PORT", "") or 587),
        smtp_user=_real(os.environ.get("HUB_SMTP_USER", "")),
        smtp_password=_real(os.environ.get("HUB_SMTP_PASSWORD", "")),
        smtp_from=_real(os.environ.get("HUB_SMTP_FROM", "")),
    )
