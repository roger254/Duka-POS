"""Push notifications (multi-device Phase 5).

Devices register a push token for the person logged in on them. When a phone asks to start a
shift, the Hub tells every approver (owner, or someone with manageUsers) on another device.

Sending goes through a PushSender. Until a Firebase project exists the Hub uses LogPushSender,
which only logs that a push would have gone out (never the token). An FCM sender plugs in later
without touching the callers.
"""

import json
import logging
import sqlite3
from datetime import UTC, datetime
from typing import Protocol

from app.shifts import APPROVER_PERMISSION

log = logging.getLogger("duka_hub.push")

PLATFORMS = ("android", "ios", "windows", "web")


class PushError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


class PushSender(Protocol):
    def send(self, token: str, data: dict[str, str]) -> None: ...


class LogPushSender:
    """No push provider yet: write a log line instead of sending."""

    def send(self, token: str, data: dict[str, str]) -> None:
        log.info("push not sent (no provider configured): kind=%s", data.get("kind"))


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


def send_all(sender: PushSender, tokens: list[str], data: dict[str, str]) -> None:
    """Runs after the response: a failed push must never fail the shift request."""
    for token in tokens:
        try:
            sender.send(token, data)
        except Exception:  # noqa: BLE001 - one bad token must not stop the rest
            log.exception("push failed: kind=%s", data.get("kind"))
