"""Push notifications (multi-device Phase 5).

Devices register a push token for the person logged in on them. When a phone asks to start a
shift, the Hub tells every approver (owner, or someone with manageUsers) on another device.

Sending goes through a PushSender: FcmPushSender when FCM_PROJECT_ID and
FCM_SERVICE_ACCOUNT_FILE are set, otherwise LogPushSender, which only logs that a push would
have gone out. Tokens and keys are never logged.
"""

import base64
import json
import logging
import sqlite3
import threading
import time
from datetime import UTC, datetime
from typing import Protocol

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

from app.db import connect
from app.shifts import APPROVER_PERMISSION

log = logging.getLogger("duka_hub.push")

PLATFORMS = ("android", "ios", "windows", "web")


class PushError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


class PushSender(Protocol):
    def send(self, token: str, data: dict[str, str]) -> bool:
        """Sends one push. Returns False when the token is dead (the app was removed)."""
        ...


class LogPushSender:
    """No push provider yet: write a log line instead of sending."""

    def send(self, token: str, data: dict[str, str]) -> bool:
        log.info("push not sent (no provider configured): kind=%s", data.get("kind"))
        return True


# Firebase Cloud Messaging HTTP v1 (checked against the Firebase docs on 2026-12-16).
FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"  # noqa: S105 - a URL, not a secret


def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


class FcmPushSender:
    """Sends with a Firebase service account: signs a short JWT (RS256), swaps it for an
    access token (reused until shortly before it expires), then calls messages:send."""

    def __init__(self, project_id: str, service_account: dict, http: httpx.Client | None = None):
        self._project = project_id
        self._email = service_account["client_email"]
        self._key = serialization.load_pem_private_key(
            service_account["private_key"].encode(), password=None
        )
        self._http = http or httpx.Client(timeout=10)
        self._token = ""
        self._token_until = 0.0
        self._lock = threading.Lock()

    @classmethod
    def from_file(cls, project_id: str, path: str) -> "FcmPushSender":
        with open(path, encoding="utf-8") as f:
            return cls(project_id, json.load(f))

    def _access_token(self) -> str:
        with self._lock:
            now = time.time()
            if self._token and now < self._token_until:
                return self._token
            header = _b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
            claims = _b64(
                json.dumps(
                    {
                        "iss": self._email,
                        "scope": FCM_SCOPE,
                        "aud": GOOGLE_TOKEN_URL,
                        "iat": int(now),
                        "exp": int(now) + 3600,
                    }
                ).encode()
            )
            signing_input = f"{header}.{claims}".encode()
            signature = self._key.sign(signing_input, padding.PKCS1v15(), hashes.SHA256())
            r = self._http.post(
                GOOGLE_TOKEN_URL,
                data={
                    "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
                    "assertion": f"{header}.{claims}.{_b64(signature)}",
                },
            )
            r.raise_for_status()
            body = r.json()
            self._token = body["access_token"]
            # Renew 5 minutes early so a token never expires mid-send.
            self._token_until = now + int(body.get("expires_in", 3600)) - 300
            return self._token

    def send(self, token: str, data: dict[str, str]) -> bool:
        message = {
            "token": token,
            "data": data,
            "android": {"priority": "high"},
        }
        title, body = _notification_text(data)
        if title:
            message["notification"] = {"title": title, "body": body}
        r = self._http.post(
            f"https://fcm.googleapis.com/v1/projects/{self._project}/messages:send",
            json={"message": message},
            headers={"Authorization": f"Bearer {self._access_token()}"},
        )
        if r.status_code == 404 or (r.status_code == 400 and "registration" in r.text.lower()):
            return False  # UNREGISTERED, or a malformed token: forget it
        r.raise_for_status()
        return True


def _notification_text(data: dict[str, str]) -> tuple[str, str]:
    """What the phone shows in its notification shade. English: the shade can't follow each
    person's app language, and the card in the app (en/sw) has the details."""
    if data.get("kind") == "shift_request":
        return (
            "Shift request",
            f"{data.get('user_name', '')} wants to start selling on {data.get('device_name', '')}.",
        )
    return "", ""


def sender_from_settings(project_id: str, service_account_file: str) -> PushSender:
    """FCM when a project id and a readable key file are set, else log only (never crashes
    the Hub over a missing or broken key)."""
    if not (project_id and service_account_file):
        log.info("push: off (FCM_PROJECT_ID or FCM_SERVICE_ACCOUNT_FILE not set), only logging")
        return LogPushSender()
    try:
        sender = FcmPushSender.from_file(project_id, service_account_file)
    except (OSError, ValueError, KeyError) as e:
        log.error("push disabled: could not load the Firebase key file (%s)", type(e).__name__)
        return LogPushSender()
    log.info("push: Firebase Cloud Messaging on for project %s", project_id)
    return sender


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def register_token(
    conn: sqlite3.Connection, device: dict, user_uuid: str, token: str, platform: str
) -> None:
    if platform not in PLATFORMS:
        raise PushError(400, "Unknown platform.")
    known = conn.execute(
        "SELECT 1 FROM sync_records WHERE shop_id = ? AND entity = 'users' AND uuid = ?",
        (device["shop_id"], user_uuid),
    ).fetchone()
    if known is None:
        raise PushError(404, "This person is not on the Hub yet. Sync the main till first.")
    conn.execute(
        """
        INSERT INTO push_tokens (device_id, shop_id, user_uuid, token, platform, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (device_id) DO UPDATE SET
            user_uuid = excluded.user_uuid, token = excluded.token,
            platform = excluded.platform, updated_at = excluded.updated_at
        """,
        (device["id"], device["shop_id"], user_uuid, token, platform, _now()),
    )


def clear_token(conn: sqlite3.Connection, device: dict) -> None:
    conn.execute("DELETE FROM push_tokens WHERE device_id = ?", (device["id"],))


def approver_tokens(
    conn: sqlite3.Connection, shop_id: int, *, skip_device: int, skip_user: str
) -> list[str]:
    """Tokens of approvers on live devices, other than the asking device and person."""
    rows = conn.execute(
        """
        SELECT t.token, t.user_uuid, r.payload
        FROM push_tokens t
        JOIN devices d ON d.id = t.device_id AND d.revoked_at IS NULL
        JOIN sync_records r ON r.shop_id = t.shop_id AND r.entity = 'users' AND r.uuid = t.user_uuid
        WHERE t.shop_id = ? AND t.device_id != ?
        """,
        (shop_id, skip_device),
    ).fetchall()
    tokens = []
    for row in rows:
        if row["user_uuid"] == skip_user:
            continue
        user = json.loads(row["payload"])
        can = bool(user.get("is_owner")) or APPROVER_PERMISSION in (user.get("permissions") or [])
        if can and user.get("active", True):
            tokens.append(row["token"])
    return tokens


def shift_request_message(view: dict) -> dict[str, str]:
    """Data payload for "someone asked to start a shift" (FCM data values must be strings)."""
    return {
        "kind": "shift_request",
        "request_id": str(view["id"]),
        "user_name": view["user_name"],
        "device_name": view["device_name"],
    }


def send_all(
    sender: PushSender, tokens: list[str], data: dict[str, str], db_path: str | None = None
) -> None:
    """Runs after the response: a failed push must never fail the shift request.

    Dead tokens (app uninstalled) are deleted, using a fresh connection to [db_path].
    """
    dead = []
    for token in tokens:
        try:
            if not sender.send(token, data):
                dead.append(token)
        except Exception:  # noqa: BLE001 - one bad token must not stop the rest
            log.warning("push failed: kind=%s", data.get("kind"), exc_info=False)
    if dead and db_path:
        conn = connect(db_path)
        try:
            conn.executemany("DELETE FROM push_tokens WHERE token = ?", [(t,) for t in dead])
        finally:
            conn.close()
