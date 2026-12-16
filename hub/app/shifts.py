"""Phone shifts (multi-device Phase 4): a phone asks to start a shift, the owner's till decides.

A phone sends its device token and the person who logged in on it. The owner (or a manager)
approves, declines or later revokes it from the main till, which holds the shop API key:
phones never get that key, so a phone can't approve itself. From Phase 5 an approver can also
decide on their own linked phone, but only with their PIN, checked here.

An approved shift lasts until the shop's closing time (synced shop settings `close_time`,
"HH:MM", Kenya time), or midnight when none is set or it has passed. Every answer carries the
Hub's clock (`server_time`) so a phone can tell when its pass runs out even if its own clock
is wrong.
"""

import json
import re
import sqlite3
from datetime import UTC, datetime, timedelta, timezone

import bcrypt

from app.sync import SHOP_SETTINGS_UUID

# Kenya has no daylight saving, so a fixed offset is exact (and needs no tz database).
EAT = timezone(timedelta(hours=3), "EAT")
# A request nobody answered is dropped after this long, so the phone can ask again.
PENDING_TTL = timedelta(hours=1)
# Who may approve: the owner, or anyone allowed to manage staff (the app's manager role).
APPROVER_PERMISSION = "manageUsers"
SELL_PERMISSION = "sell"
# Deciding from a phone needs the approver's PIN. Wrong PINs are capped per device and
# per person, so a 4-digit PIN can't be guessed through the Hub.
PIN_ATTEMPT_WINDOW = timedelta(minutes=15)
MAX_WRONG_PINS = 5

_HHMM = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


class ShiftError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _iso(dt: datetime) -> str:
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse(value: str) -> datetime:
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)


def shift_end(now: datetime, close_time: str | None) -> datetime:
    """When a shift approved at `now` ends: today's closing time, else the coming midnight."""
    local = now.astimezone(EAT)
    midnight = (local + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
    match = _HHMM.match(close_time or "")
    if match:
        close = local.replace(hour=int(match[1]), minute=int(match[2]), second=0, microsecond=0)
        if close > local:
            return close.astimezone(UTC)
    return midnight.astimezone(UTC)


class Shifts:
    def __init__(self, conn: sqlite3.Connection, now: datetime | None = None):
        self._conn = conn
        self._now = now or datetime.now(UTC)
        # Set by request(): True when it made a new request (so approvers get one push).
        self.created = False

    # ------------------------------------------------------------------ lookups

    def _record(self, shop_id: int, entity: str, uuid: str) -> dict | None:
        row = self._conn.execute(
            "SELECT payload FROM sync_records WHERE shop_id = ? AND entity = ? AND uuid = ?",
            (shop_id, entity, uuid),
        ).fetchone()
        return json.loads(row["payload"]) if row else None

    def _person(self, shop_id: int, user_uuid: str) -> dict:
        user = self._record(shop_id, "users", user_uuid)
        if user is None or not user.get("active", True):
            raise ShiftError(404, "This person is not on the Hub yet. Sync the main till first.")
        return user

    @staticmethod
    def _can(user: dict, permission: str) -> bool:
        return bool(user.get("is_owner")) or permission in (user.get("permissions") or [])

    def _view(self, row: sqlite3.Row) -> dict:
        status = row["status"]
        if status == "approved" and _parse(row["expires_at"]) <= self._now:
            status = "expired"
        if status == "pending" and _parse(row["requested_at"]) + PENDING_TTL <= self._now:
            status = "expired"
        device = self._conn.execute(
            "SELECT name FROM devices WHERE id = ?", (row["device_id"],)
        ).fetchone()
        return {
            "id": row["id"],
            "status": status,
            "user_uuid": row["user_uuid"],
            "user_name": row["user_name"],
            "device_id": row["device_id"],
            "device_name": device["name"] if device else "",
            "requested_at": row["requested_at"],
            "expires_at": row["expires_at"],
            "decided_at": row["decided_at"],
            "server_time": _iso(self._now),
        }

    def _row(self, shop_id: int, request_id: int) -> sqlite3.Row:
        row = self._conn.execute(
            "SELECT * FROM shift_requests WHERE id = ? AND shop_id = ?", (request_id, shop_id)
        ).fetchone()
        if row is None:
            raise ShiftError(404, "No such shift request.")
        return row

    # ------------------------------------------------------------------ phone side

    def request(self, device: dict, user_uuid: str) -> dict:
        """A phone asks for a shift for the person logged in on it.

        Asking again returns the same live request (pending or approved) instead of a new one.
        """
        shop_id = device["shop_id"]
        user = self._person(shop_id, user_uuid)
        if not self._can(user, SELL_PERMISSION):
            raise ShiftError(403, "This person is not allowed to sell.")
        self._conn.execute("BEGIN IMMEDIATE")
        try:
            for row in self._conn.execute(
                """
                SELECT * FROM shift_requests
                WHERE shop_id = ? AND device_id = ? AND user_uuid = ?
                  AND status IN ('pending', 'approved')
                ORDER BY id DESC
                """,
                (shop_id, device["id"], user_uuid),
            ).fetchall():
                if self._view(row)["status"] in ("pending", "approved"):
                    self._conn.execute("COMMIT")
                    return self._view(row)
            cur = self._conn.execute(
                """
                INSERT INTO shift_requests
                    (shop_id, device_id, user_uuid, user_name, status, requested_at)
                VALUES (?, ?, ?, ?, 'pending', ?)
                """,
                (shop_id, device["id"], user_uuid, str(user.get("name", "")), _iso(self._now)),
            )
            self._conn.execute("COMMIT")
        except Exception:
            self._conn.execute("ROLLBACK")
            raise
        self.created = True
        return self._view(self._row(shop_id, cur.lastrowid))

    def get_for_device(self, device: dict, request_id: int) -> dict:
        row = self._row(device["shop_id"], request_id)
        if row["device_id"] != device["id"]:
            raise ShiftError(404, "No such shift request.")
        return self._view(row)

    # ------------------------------------------------------------------ till side (API key)

    def live(self, shop_id: int) -> list[dict]:
        """Requests waiting for an answer, and shifts still running, newest first."""
        rows = self._conn.execute(
            """
            SELECT * FROM shift_requests
            WHERE shop_id = ? AND status IN ('pending', 'approved')
            ORDER BY id DESC
            """,
            (shop_id,),
        ).fetchall()
        views = [self._view(r) for r in rows]
        return [v for v in views if v["status"] in ("pending", "approved")]

    def decide(self, shop_id: int, request_id: int, decision: str, approver_uuid: str) -> dict:
        """approve / decline a pending request, or revoke a running shift."""
        approver = self._person(shop_id, approver_uuid)
        if not self._can(approver, APPROVER_PERMISSION):
            raise ShiftError(403, "Only the owner or a manager can decide phone shifts.")
        self._conn.execute("BEGIN IMMEDIATE")
        try:
            row = self._row(shop_id, request_id)
            current = self._view(row)["status"]
            if row["user_uuid"] == approver_uuid and decision == "approve":
                raise ShiftError(403, "Nobody can approve their own shift.")
            allowed = {"approve": "pending", "decline": "pending", "revoke": "approved"}
            if decision not in allowed:
                raise ShiftError(400, "Decision must be approve, decline or revoke.")
            if current != allowed[decision]:
                raise ShiftError(409, f"This request is already {current}.")
            new_status = {"approve": "approved", "decline": "declined", "revoke": "revoked"}
            expires = row["expires_at"]
            if decision == "approve":
                settings = self._record(shop_id, "shop_settings", SHOP_SETTINGS_UUID) or {}
                expires = _iso(shift_end(self._now, settings.get("close_time")))
            self._conn.execute(
                """
                UPDATE shift_requests
                SET status = ?, expires_at = ?, decided_by_user_uuid = ?, decided_at = ?
                WHERE id = ?
                """,
                (new_status[decision], expires, approver_uuid, _iso(self._now), request_id),
            )
            self._conn.execute("COMMIT")
        except Exception:
            self._conn.execute("ROLLBACK")
            raise
        return self._view(self._row(shop_id, request_id))

    # ------------------------------------------------------------------ approver's phone (PIN)

    def decide_on_device(
        self, device: dict, request_id: int, decision: str, approver_uuid: str, pin: str
    ) -> dict:
        """The owner or a manager decides from their own linked phone.

        A device token alone is not enough: the Hub checks the approver's PIN against the
        bcrypt hash synced from the main till, and caps wrong PINs per device and per person.
        """
        shop_id = device["shop_id"]
        self._check_pin_attempts(device["id"], approver_uuid)
        approver = self._person(shop_id, approver_uuid)
        stored = approver.get("pin_hash")
        if not isinstance(stored, str) or not _pin_matches(pin, stored):
            self._conn.execute(
                "INSERT INTO pin_attempts (device_id, user_uuid, attempted_at) VALUES (?, ?, ?)",
                (device["id"], approver_uuid, _iso(self._now)),
            )
            raise ShiftError(403, "Wrong PIN.")
        return self.decide(shop_id, request_id, decision, approver_uuid)

    def _check_pin_attempts(self, device_id: int, user_uuid: str) -> None:
        since = _iso(self._now - PIN_ATTEMPT_WINDOW)
        self._conn.execute("DELETE FROM pin_attempts WHERE attempted_at < ?", (since,))
        by_device, by_person = self._conn.execute(
            """
            SELECT COALESCE(SUM(device_id = ?), 0), COALESCE(SUM(user_uuid = ?), 0)
            FROM pin_attempts WHERE attempted_at >= ?
            """,
            (device_id, user_uuid, since),
        ).fetchone()
        if by_device >= MAX_WRONG_PINS or by_person >= MAX_WRONG_PINS:
            raise ShiftError(429, "Too many wrong PINs. Wait 15 minutes and try again.")


def _pin_matches(pin: str, stored: str) -> bool:
    try:
        return bcrypt.checkpw(pin.encode(), stored.encode())
    except ValueError:  # not a bcrypt hash
        return False
