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
    # Duka POS's OWN M-Pesa account, for shops paying their subscription (website / desktop).
    # Not a shop's account. All of key, secret, passkey, shortcode and callback secret are
    # needed, or paying by M-Pesa stays off.
    billing_mpesa_environment: str = "sandbox"
    billing_mpesa_type: str = "paybill"
    billing_mpesa_shortcode: str = ""
    billing_mpesa_party_b: str = ""
    billing_mpesa_consumer_key: str = ""
    billing_mpesa_consumer_secret: str = ""
    billing_mpesa_passkey: str = ""
    # Long random string in the callback URL, so only Safaricom (who got the URL) can call it.
    billing_callback_secret: str = ""
    # Subscription reminder emails: minutes between checks. 0 turns them off (the default
    # for tests). Production defaults to 60. Needs an email backend.
    reminder_interval_minutes: int = 0
    # Public website download links. Empty shows "coming soon".
    site_play_url: str = ""
    site_windows_url: str = ""
    # Google Play: the app's package name and a service-account JSON (a PATH, like FCM).
    # Empty = the "Refresh from Play" button says Play is not connected. The account
    # needs View on the app in Play Console and the Google Play Android Developer API
    # enabled in its Cloud project.
    play_package_name: str = "ke.dukapos.duka_pos"
    play_service_account_file: str = ""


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
        billing_mpesa_environment=os.environ.get("HUB_BILLING_MPESA_ENVIRONMENT", "sandbox"),
        billing_mpesa_type=os.environ.get("HUB_BILLING_MPESA_TYPE", "paybill"),
        billing_mpesa_shortcode=_real(os.environ.get("HUB_BILLING_MPESA_SHORTCODE", "")),
        billing_mpesa_party_b=_real(os.environ.get("HUB_BILLING_MPESA_PARTY_B", "")),
        billing_mpesa_consumer_key=_real(os.environ.get("HUB_BILLING_MPESA_CONSUMER_KEY", "")),
        billing_mpesa_consumer_secret=_real(
            os.environ.get("HUB_BILLING_MPESA_CONSUMER_SECRET", "")
        ),
        billing_mpesa_passkey=_real(os.environ.get("HUB_BILLING_MPESA_PASSKEY", "")),
        billing_callback_secret=_real(os.environ.get("HUB_BILLING_CALLBACK_SECRET", "")),
        reminder_interval_minutes=int(os.environ.get("HUB_REMINDER_INTERVAL_MINUTES", "") or 60),
        site_play_url=_real(os.environ.get("HUB_SITE_PLAY_URL", "")),
        site_windows_url=_real(os.environ.get("HUB_SITE_WINDOWS_URL", "")),
        play_package_name=os.environ.get("HUB_PLAY_PACKAGE", "ke.dukapos.duka_pos").strip(),
        play_service_account_file=_real(os.environ.get("HUB_PLAY_SERVICE_ACCOUNT_FILE", "")),
    )
