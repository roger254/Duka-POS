"""Shop subscriptions and signed licences.

A shop's subscription is one row: paid_until (end of the trial or of the last paid period),
the plan, and whether the owner of Duka POS suspended it. Status follows from the date:

    trial / active  until paid_until
    grace           for grace_days after that (a setting, default 7)
    expired         after the grace period (the app goes read-only)
    suspended       set by hand in the dashboard (also read-only)

Every payment or free extension goes into subscription_payments (append-only), with the
period it bought. A repeated notice (same source + reference) never extends twice.

Devices get a **licence**: the status signed with Ed25519, so the app can check it offline
and nobody can make one without the Hub's private key (HUB_LICENCE_SIGNING_KEY).
"""

import base64
import json
import secrets
import sqlite3
from calendar import monthrange
from datetime import UTC, datetime, timedelta

from cryptography.hazmat.primitives.asymmetric.ed25519 import (
    Ed25519PrivateKey,
    Ed25519PublicKey,
)
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

ISO = "%Y-%m-%dT%H:%M:%SZ"
SOURCES = ("mpesa", "card", "play", "admin")
# Billing settings and their defaults. Trial: 100 products, the owner's phone plus 2 tills.
SETTINGS = {
    "trial_days": 30,
    "grace_days": 7,
    "trial_max_devices": 3,
    "trial_max_products": 100,
}


class BillingError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


def now_utc() -> datetime:
    return datetime.now(UTC).replace(microsecond=0)


def iso(dt: datetime) -> str:
    return dt.astimezone(UTC).strftime(ISO)


def parse(s: str) -> datetime:
    return datetime.strptime(s, ISO).replace(tzinfo=UTC)


def add_months(dt: datetime, months: int) -> datetime:
    """Same day next month; the 31st becomes the last day of a shorter month."""
    month0 = dt.month - 1 + months
    year, month = dt.year + month0 // 12, month0 % 12 + 1
    day = min(dt.day, monthrange(year, month)[1])
    return dt.replace(year=year, month=month, day=day)


# ------------------------------------------------------------------ settings


def setting(conn: sqlite3.Connection, key: str, default: int) -> int:
    row = conn.execute("SELECT value FROM billing_settings WHERE key = ?", (key,)).fetchone()
    try:
        return int(row["value"]) if row else default
    except ValueError:
        return default


def set_setting(conn: sqlite3.Connection, key: str, value: int) -> None:
    if key not in SETTINGS or value < 0:
        raise BillingError("Unknown setting or negative value")
    conn.execute(
        "INSERT INTO billing_settings (key, value) VALUES (?, ?) "
        "ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        (key, str(value)),
    )


# ------------------------------------------------------------------ subscriptions


def start_trial(conn: sqlite3.Connection, shop_id: int, now: datetime | None = None) -> None:
    """Gives a new shop its trial. Does nothing if it already has a subscription."""
    now = now or now_utc()
    days = setting(conn, "trial_days", 30)
    conn.execute(
        "INSERT INTO subscriptions (shop_id, paid_until, on_trial) VALUES (?, ?, 1) "
        "ON CONFLICT (shop_id) DO NOTHING",
        (shop_id, iso(now + timedelta(days=days))),
    )


def status(conn: sqlite3.Connection, shop_id: int, now: datetime | None = None) -> dict:
    """What the shop may do right now. Creates the trial if the shop has none yet."""
    now = now or now_utc()
    start_trial(conn, shop_id, now)
    row = conn.execute(
        """SELECT s.*, p.code AS plan_code, p.max_devices AS plan_max_devices
           FROM subscriptions s LEFT JOIN plans p ON p.id = s.plan_id
           WHERE s.shop_id = ?""",
        (shop_id,),
    ).fetchone()
    return describe(
        row,
        now,
        grace_days=setting(conn, "grace_days", 7),
        trial_max_devices=setting(conn, "trial_max_devices", 3),
        trial_max_products=setting(conn, "trial_max_products", 100),
    )


def describe(
    row,
    now: datetime,
    *,
    grace_days: int,
    trial_max_devices: int,
    trial_max_products: int = SETTINGS["trial_max_products"],
) -> dict:
    """Status from a subscriptions row joined with plan_code / plan_max_devices.

    Pure (no writes), so the dashboard can list shops without starting their trials.
    """
    shop_id = row["shop_id"]
    paid_until = parse(row["paid_until"])
    grace_until = paid_until + timedelta(days=grace_days)
    if row["suspended"]:
        state = "suspended"
    elif now < paid_until:
        state = "trial" if row["on_trial"] else "active"
    elif now < grace_until:
        state = "grace"
    else:
        state = "expired"
    max_devices = trial_max_devices if row["on_trial"] else row["plan_max_devices"] or 1
    return {
        "shop_id": shop_id,
        "status": state,
        "plan": row["plan_code"],
        "on_trial": bool(row["on_trial"]),
        "paid_until": iso(paid_until),
        "grace_until": iso(grace_until),
        "max_devices": max_devices,
        # None = no limit (paid plans).
        "max_products": trial_max_products if row["on_trial"] else None,
        "read_only": state in ("expired", "suspended"),
    }


def extend(
    conn: sqlite3.Connection,
    shop_id: int,
    *,
    source: str,
    reference: str,
    amount_cents: int = 0,
    plan_code: str | None = None,
    days: int | None = None,
    note: str | None = None,
    now: datetime | None = None,
) -> dict:
    """Records a payment (or a free extension) and moves paid_until forward.

    The new period starts at the later of now and the current paid_until, so paying early
    never loses days. Either plan_code (a month or a year) or days must be given.
    Returns the shop's new status. A repeated (source, reference) changes nothing.
    """
    if source not in SOURCES:
        raise BillingError("Unknown payment source")
    if not reference or len(reference) > 120:
        raise BillingError("Payment reference is required")
    if (plan_code is None) == (days is None):
        raise BillingError("Give either a plan or a number of days")
    if days is not None and not 1 <= days <= 3660:
        raise BillingError("Days must be between 1 and 3660")
    if amount_cents < 0:
        raise BillingError("Amount cannot be negative")
    now = now or now_utc()

    conn.execute("BEGIN IMMEDIATE")
    try:
        start_trial(conn, shop_id, now)
        seen = conn.execute(
            "SELECT 1 FROM subscription_payments WHERE source = ? AND reference = ?",
            (source, reference),
        ).fetchone()
        if seen is None:
            plan = None
            if plan_code is not None:
                plan = conn.execute("SELECT * FROM plans WHERE code = ?", (plan_code,)).fetchone()
                if plan is None:
                    raise BillingError("Unknown plan", 404)
            sub = conn.execute(
                "SELECT * FROM subscriptions WHERE shop_id = ?", (shop_id,)
            ).fetchone()
            start = max(now, parse(sub["paid_until"]))
            if plan is not None:
                end = add_months(start, 1 if plan["period"] == "month" else 12)
            else:
                end = start + timedelta(days=days)
            conn.execute(
                """INSERT INTO subscription_payments (shop_id, source, reference, amount_cents,
                       plan_id, period_from, period_to, note)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
                (
                    shop_id,
                    source,
                    reference,
                    amount_cents,
                    plan["id"] if plan else None,
                    iso(start),
                    iso(end),
                    note,
                ),
            )
            # A free extension during the trial keeps it a trial; a plan ends the trial.
            conn.execute(
                """UPDATE subscriptions SET paid_until = ?,
                       plan_id = COALESCE(?, plan_id),
                       on_trial = CASE WHEN ? IS NULL THEN on_trial ELSE 0 END,
                       updated_at = ?
                   WHERE shop_id = ?""",
                (
                    iso(end),
                    plan["id"] if plan else None,
                    plan["id"] if plan else None,
                    iso(now),
                    shop_id,
                ),
            )
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    return status(conn, shop_id, now)


def set_subscription(
    conn: sqlite3.Connection,
    shop_id: int,
    *,
    plan_code: str | None,
    paid_until: datetime,
    note: str | None = None,
    now: datetime | None = None,
) -> dict:
    """The admin sets a shop's plan and paid-until date directly (plan None = on trial).

    Unlike extend(), this can also shorten a period. The change is written to the ledger as
    an 'admin' entry with the old and new dates, so the history stays complete.
    """
    now = now or now_utc()
    if note is not None and len(note) > 200:
        raise BillingError("Note is too long")
    conn.execute("BEGIN IMMEDIATE")
    try:
        start_trial(conn, shop_id, now)
        plan = None
        if plan_code is not None:
            plan = conn.execute("SELECT * FROM plans WHERE code = ?", (plan_code,)).fetchone()
            if plan is None:
                raise BillingError("Unknown plan", 404)
        sub = conn.execute("SELECT * FROM subscriptions WHERE shop_id = ?", (shop_id,)).fetchone()
        what = f"set to {plan['name'] if plan else 'trial'} until {iso(paid_until)}"
        conn.execute(
            """INSERT INTO subscription_payments (shop_id, source, reference, amount_cents,
                   plan_id, period_from, period_to, note)
               VALUES (?, 'admin', ?, 0, ?, ?, ?, ?)""",
            (
                shop_id,
                admin_reference(),
                plan["id"] if plan else None,
                sub["paid_until"],
                iso(paid_until),
                f"{what}. {note}" if note else what,
            ),
        )
        conn.execute(
            """UPDATE subscriptions SET paid_until = ?, plan_id = ?, on_trial = ?, updated_at = ?
               WHERE shop_id = ?""",
            (iso(paid_until), plan["id"] if plan else None, int(plan is None), iso(now), shop_id),
        )
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    return status(conn, shop_id, now)


def set_suspended(conn: sqlite3.Connection, shop_id: int, suspended: bool) -> bool:
    start_trial(conn, shop_id)
    cur = conn.execute(
        "UPDATE subscriptions SET suspended = ?, updated_at = ? WHERE shop_id = ?",
        (1 if suspended else 0, iso(now_utc()), shop_id),
    )
    return cur.rowcount == 1


def admin_reference() -> str:
    return f"admin-{iso(now_utc())}-{secrets.token_hex(4)}"


# ------------------------------------------------------------------ licences


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def new_licence_keypair() -> tuple[str, str]:
    """(private, public), both base64 of the raw 32-byte keys."""
    key = Ed25519PrivateKey.generate()
    private = key.private_bytes_raw()
    public = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    return base64.b64encode(private).decode("ascii"), base64.b64encode(public).decode("ascii")


class LicenceSigner:
    def __init__(self, private_key_b64: str):
        try:
            raw = base64.b64decode(private_key_b64, validate=True)
            self._key = Ed25519PrivateKey.from_private_bytes(raw)
        except ValueError as e:
            raise RuntimeError("HUB_LICENCE_SIGNING_KEY is not a valid Ed25519 key") from e

    def public_key_b64(self) -> str:
        raw = self._key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        return base64.b64encode(raw).decode("ascii")

    def sign(self, licence_status: dict, now: datetime | None = None) -> str:
        payload = {
            "v": 1,
            "shop": licence_status["shop_id"],
            "status": licence_status["status"],
            "plan": licence_status["plan"],
            "paid_until": licence_status["paid_until"],
            "grace_until": licence_status["grace_until"],
            "max_devices": licence_status["max_devices"],
            # Added later: apps that don't know it ignore it (still licence version 1).
            "max_products": licence_status.get("max_products"),
            "issued_at": iso(now or now_utc()),
        }
        body = _b64(json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8"))
        return body + "." + _b64(self._key.sign(body.encode("ascii")))


def verify_licence(token: str, public_key_b64: str) -> dict | None:
    """What the app does (in Dart): check the signature, then read the payload."""
    try:
        body, sig = token.split(".")
        key = Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key_b64))
        key.verify(_unb64(sig), body.encode("ascii"))
        return json.loads(_unb64(body))
    except Exception:  # noqa: BLE001 - any failure means "not a valid licence"
        return None
