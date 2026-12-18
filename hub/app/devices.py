"""Device registry and one-time 6-digit invite codes (multi-device Phase 2)."""

import json
import secrets
import sqlite3
from datetime import UTC, datetime, timedelta

from app import billing
from app.keys import token_hash

_CODE_DIGITS = 6
_DEFAULT_TTL_MINUTES = 15
_MAX_CODE_ATTEMPTS = 10

# Redeem is unauthenticated and a code is only 6 digits, so failed guesses are capped.
# Per client: a person mistyping a few times is fine; a script is not.
# Overall: stops guessing spread across many addresses (at the cost of briefly blocking
# everyone if the Hub is under attack).
ATTEMPT_WINDOW = timedelta(minutes=15)
MAX_FAILURES_PER_CLIENT = 10
MAX_FAILURES_OVERALL = 200

_PREFIX = {"till": "TILL", "phone": "PH"}


class DeviceError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _now_iso(dt: datetime | None = None) -> str:
    return (dt or datetime.now(UTC)).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse_iso(value: str) -> datetime:
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)


class Devices:
    def __init__(self, conn: sqlite3.Connection, public_url: str = ""):
        self._conn = conn
        self._public_url = public_url.rstrip("/")

    def create_invite(
        self,
        shop_id: int,
        *,
        staff_name: str,
        device_type: str,
        local_user_id: int | None = None,
        ttl_minutes: int = _DEFAULT_TTL_MINUTES,
    ) -> dict:
        if device_type not in _PREFIX:
            raise DeviceError(400, "device_type must be 'till' or 'phone'")
        name = staff_name.strip()
        if not name or len(name) > 60:
            raise DeviceError(400, "staff_name must be 1-60 characters")
        self.check_room(shop_id)  # say so now, not after the new device types the code
        ttl = max(1, min(ttl_minutes, 60))
        now = datetime.now(UTC)
        expires_at = _now_iso(now + timedelta(minutes=ttl))

        # Expired, unused invites free up their codes.
        self._conn.execute(
            "DELETE FROM invites WHERE used_at IS NULL AND expires_at < ?", (_now_iso(now),)
        )
        for _ in range(_MAX_CODE_ATTEMPTS):
            code = f"{secrets.randbelow(10**_CODE_DIGITS):0{_CODE_DIGITS}d}"
            try:
                cur = self._conn.execute(
                    """
                    INSERT INTO invites
                        (shop_id, staff_name, local_user_id, device_type, code_hash, expires_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (shop_id, name, local_user_id, device_type, token_hash(code), expires_at),
                )
                break
            except sqlite3.IntegrityError:
                continue  # another live invite already has this code
        else:
            raise DeviceError(500, "Could not generate a unique invite code")

        qr_payload = json.dumps(
            {"hub_url": self._public_url, "code": code, "expires_at": expires_at},
            separators=(",", ":"),
        )
        return {
            "invite_id": cur.lastrowid,
            "code": code,
            "expires_at": expires_at,
            "device_type": device_type,
            "qr_payload": qr_payload,
        }

    def redeem_invite(self, *, code: str, device_name: str, client: str = "unknown") -> dict:
        clean_code = code.strip()
        if len(clean_code) != _CODE_DIGITS or not clean_code.isdigit():
            raise DeviceError(400, "Invite code must be 6 digits")
        name = device_name.strip()
        if not name or len(name) > 60:
            raise DeviceError(400, "device_name must be 1-60 characters")

        self._check_attempts(client)
        try:
            return self._redeem(token_hash(clean_code), name)
        except DeviceError as e:
            if e.status in (404, 410):
                # Recorded outside the redeem transaction, which has been rolled back.
                self._conn.execute(
                    "INSERT INTO invite_attempts (client, attempted_at) VALUES (?, ?)",
                    (client, _now_iso()),
                )
            raise

    def _check_attempts(self, client: str) -> None:
        since = _now_iso(datetime.now(UTC) - ATTEMPT_WINDOW)
        self._conn.execute("DELETE FROM invite_attempts WHERE attempted_at < ?", (since,))
        mine, overall = self._conn.execute(
            """
            SELECT COALESCE(SUM(client = ?), 0), COUNT(*)
            FROM invite_attempts WHERE attempted_at >= ?
            """,
            (client, since),
        ).fetchone()
        if mine >= MAX_FAILURES_PER_CLIENT or overall >= MAX_FAILURES_OVERALL:
            raise DeviceError(429, "Too many wrong codes. Wait 15 minutes and try again.")

    def _redeem(self, hashed_code: str, name: str) -> dict:
        now = datetime.now(UTC)
        now_iso = _now_iso(now)

        self._conn.execute("BEGIN IMMEDIATE")
        try:
            # Only unused invites: a used code says "not found", same as a wrong guess.
            invite = self._conn.execute(
                """
                SELECT i.id, i.shop_id, i.staff_name, i.local_user_id, i.device_type,
                       i.expires_at, s.name AS shop_name, s.active AS shop_active
                FROM invites i
                JOIN shops s ON s.id = i.shop_id
                WHERE i.code_hash = ? AND i.used_at IS NULL
                """,
                (hashed_code,),
            ).fetchone()
            if invite is None or invite["shop_active"] != 1:
                raise DeviceError(404, "Invite code not found")
            if _parse_iso(invite["expires_at"]) < now:
                raise DeviceError(410, "Invite code expired")

            shop_id = int(invite["shop_id"])
            device_type = invite["device_type"]
            device_id, receipt_prefix, raw_token = self._new_device(
                shop_id, name, device_type, now_iso
            )
            self._conn.execute(
                "UPDATE invites SET used_at = ?, used_by_device_id = ? WHERE id = ?",
                (now_iso, device_id, invite["id"]),
            )
            self._conn.execute("COMMIT")
        except Exception:
            if self._conn.in_transaction:
                self._conn.execute("ROLLBACK")
            raise

        return {
            "device_id": device_id,
            "shop_id": shop_id,
            "shop_name": invite["shop_name"],
            "device_name": name,
            "device_type": device_type,
            "receipt_prefix": receipt_prefix,
            "staff_name": invite["staff_name"],
            "local_user_id": invite["local_user_id"],
            "device_token": raw_token,
        }

    def _new_device(
        self,
        shop_id: int,
        name: str,
        device_type: str,
        now_iso: str,
        *,
        self_registered: bool = False,
    ) -> tuple[int, str, str]:
        """Inside a write transaction: adds a device. Returns (id, receipt prefix, raw token)."""
        self.check_room(shop_id)
        count = self._conn.execute(
            "SELECT COUNT(*) FROM devices WHERE shop_id = ? AND device_type = ?",
            (shop_id, device_type),
        ).fetchone()[0]
        receipt_prefix = f"{_PREFIX[device_type]}{count + 1}"
        raw_token = secrets.token_urlsafe(32)
        cur = self._conn.execute(
            """
            INSERT INTO devices (shop_id, name, device_type, receipt_prefix, token_hash,
                                 last_seen_at, self_registered)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                shop_id,
                name,
                device_type,
                receipt_prefix,
                token_hash(raw_token),
                now_iso,
                int(self_registered),
            ),
        )
        return int(cur.lastrowid), receipt_prefix, raw_token

    def check_room(self, shop_id: int) -> None:
        """Refuses a new device when the shop already has as many as its trial or plan allows."""
        sub = billing.status(self._conn, shop_id)
        used = self._conn.execute(
            "SELECT COUNT(*) FROM devices WHERE shop_id = ? AND revoked_at IS NULL", (shop_id,)
        ).fetchone()[0]
        if used >= sub["max_devices"]:
            what = "the free trial" if sub["on_trial"] else "this plan"
            raise DeviceError(
                403,
                f"{what.capitalize()} allows {sub['max_devices']} devices and this shop has "
                f"{used}. Revoke a device you no longer use, or upgrade the subscription.",
            )

    def register_self(self, shop_id: int, *, device_name: str) -> dict:
        """The owner's till (it has the shop API key) gets its own device token for syncing."""
        name = device_name.strip()
        if not name or len(name) > 60:
            raise DeviceError(400, "device_name must be 1-60 characters")
        self._conn.execute("BEGIN IMMEDIATE")
        try:
            shop_name = self._conn.execute(
                "SELECT name FROM shops WHERE id = ?", (shop_id,)
            ).fetchone()[0]
            device_id, receipt_prefix, raw_token = self._new_device(
                shop_id, name, "till", _now_iso(), self_registered=True
            )
            self._conn.execute("COMMIT")
        except Exception:
            if self._conn.in_transaction:
                self._conn.execute("ROLLBACK")
            raise
        return {
            "device_id": device_id,
            "shop_id": shop_id,
            "shop_name": shop_name,
            "device_name": name,
            "device_type": "till",
            "receipt_prefix": receipt_prefix,
            "device_token": raw_token,
        }

    def list_devices(self, shop_id: int) -> list[dict]:
        rows = self._conn.execute(
            """
            SELECT id, name, device_type, receipt_prefix, created_at, last_seen_at, revoked_at,
                   app_version
            FROM devices
            WHERE shop_id = ?
            ORDER BY id
            """,
            (shop_id,),
        ).fetchall()
        return [dict(r) for r in rows]

    def revoke_device(self, shop_id: int, device_id: int) -> dict:
        row = self._conn.execute(
            "SELECT id, revoked_at FROM devices WHERE id = ? AND shop_id = ?",
            (device_id, shop_id),
        ).fetchone()
        if row is None:
            raise DeviceError(404, "Device not found")
        now_iso = row["revoked_at"] or _now_iso()
        if row["revoked_at"] is None:
            self._conn.execute(
                "UPDATE devices SET revoked_at = ? WHERE id = ? AND shop_id = ?",
                (now_iso, device_id, shop_id),
            )
        return {"device_id": device_id, "revoked_at": now_iso}

    def authenticate(self, raw_token: str, *, app_version: str | None = None) -> dict | None:
        """The device behind [raw_token], or None (unknown token, revoked, shop off).

        Records last_seen_at and, when the caller knows it, the app version the device
        is running (the admin page shows it, and the update policy is decided from it).
        """
        row = self._conn.execute(
            """
            SELECT d.id, d.shop_id, d.name, d.device_type, d.receipt_prefix, d.app_version,
                   s.name AS shop_name
            FROM devices d
            JOIN shops s ON s.id = d.shop_id
            WHERE d.token_hash = ? AND d.revoked_at IS NULL AND s.active = 1
            """,
            (token_hash(raw_token),),
        ).fetchone()
        if row is None:
            return None
        self._conn.execute(
            "UPDATE devices SET last_seen_at = ? WHERE id = ?",
            (_now_iso(), row["id"]),
        )
        if app_version and app_version.strip():
            self._conn.execute(
                "UPDATE devices SET app_version = ? WHERE id = ?",
                (app_version.strip()[:40], row["id"]),
            )
        return dict(row)
