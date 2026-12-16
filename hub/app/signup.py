"""Self-service shop sign-up from the app (no server command needed).

For testing it is open: anyone with the app can create a shop and get its API key, so it is
switched on only when HUB_OPEN_SIGNUP=1, and capped at MAX_PER_HOUR new shops in total (behind
Caddy every request comes from the same address, so a per-address cap would not work).
Before launch this gets an email code (docs/Subscription_Plan.md, step 2).

Every new shop starts its trial at once.
"""

import sqlite3
from datetime import timedelta

from app import billing
from app.keys import Vault
from app.payments import create_shop

MAX_PER_HOUR = 30


class SignupError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


def _clean(value: str | None, limit: int) -> str | None:
    value = (value or "").strip()
    return value[:limit] or None


def sign_up(
    conn: sqlite3.Connection,
    vault: Vault,
    *,
    shop_name: str,
    owner_name: str | None = None,
    owner_email: str | None = None,
    owner_phone: str | None = None,
) -> dict:
    """Creates the shop, its API key (returned once) and its trial."""
    name = shop_name.strip()
    if not 1 <= len(name) <= 80:
        raise SignupError("Enter the shop name (up to 80 characters).")
    since = billing.iso(billing.now_utc() - timedelta(hours=1))
    recent = conn.execute(
        "SELECT COUNT(*) FROM shops WHERE signup_source = 'app' AND created_at >= ?", (since,)
    ).fetchone()[0]
    if recent >= MAX_PER_HOUR:
        raise SignupError("Too many new shops right now. Try again in an hour.", 429)

    shop_id, api_key = create_shop(conn, vault, name)
    conn.execute(
        """UPDATE shops SET owner_name = ?, owner_email = ?, owner_phone = ?,
               signup_source = 'app' WHERE id = ?""",
        (
            _clean(owner_name, 80),
            _clean(owner_email, 254),
            _clean(owner_phone, 20),
            shop_id,
        ),
    )
    state = billing.status(conn, shop_id)  # starts the trial
    return {"shop_id": shop_id, "shop_name": name, "api_key": api_key, "subscription": state}
