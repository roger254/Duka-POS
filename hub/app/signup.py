"""Self-service shop sign-up from the app (no server command needed).

For testing it is open: anyone with the app can create a shop and get its API key, so it is
switched on only when HUB_OPEN_SIGNUP=1, and capped at MAX_PER_HOUR new shops in total (behind
Caddy every request comes from the same address, so a per-address cap would not work).

Email sign-up (HUB_EMAIL_SIGNUP=1) is the version for launch: the app sends the shop details
and the owner's email, the Hub emails a 6-digit code, and the shop is only created when the
code comes back (start_email_signup, then verify_email_signup).

Every new shop starts its trial at once.
"""

import logging
import re
import secrets
import sqlite3
from datetime import timedelta

from app import billing
from app.keys import Vault, same, token_hash
from app.mailer import Mailer
from app.payments import create_shop

log = logging.getLogger("duka_hub.signup")

MAX_PER_HOUR = 30

CODE_MINUTES = 15
CODES_PER_EMAIL_PER_HOUR = 3
# Every code is an email we pay for (or that counts against a free quota).
CODES_PER_HOUR = 60
MAX_ATTEMPTS = 5

_EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


class SignupError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


def _clean(value: str | None, limit: int) -> str | None:
    value = (value or "").strip()
    return value[:limit] or None


def _shop_name(raw: str) -> str:
    name = raw.strip()
    if not 1 <= len(name) <= 80:
        raise SignupError("Enter the shop name (up to 80 characters).")
    return name


def normalise_email(raw: str) -> str:
    email = raw.strip().lower()
    if len(email) > 254 or not _EMAIL.match(email):
        raise SignupError("Enter a valid email address.")
    return email


def mask_email(email: str) -> str:
    """'amina@example.com' -> 'a***@example.com', so logs hold less personal data."""
    name, _, domain = email.partition("@")
    return f"{name[:1]}***@{domain}" if domain else "***"


def _code_hash(email: str, code: str) -> str:
    return token_hash(f"{email}:{code}")


def sign_up(
    conn: sqlite3.Connection,
    vault: Vault,
    *,
    shop_name: str,
    owner_name: str | None = None,
    owner_email: str | None = None,
    owner_phone: str | None = None,
    email_verified: bool = False,
) -> dict:
    """Creates the shop, its API key (returned once) and its trial."""
    name = _shop_name(shop_name)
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
    if email_verified:
        conn.execute(
            "UPDATE shops SET owner_email_verified_at = ? WHERE id = ?",
            (billing.iso(billing.now_utc()), shop_id),
        )
    state = billing.status(conn, shop_id)  # starts the trial
    how = "email sign-up" if email_verified else "open sign-up"
    log.info("New shop #%s %r from the app (%s)", shop_id, name, how)
    return {"shop_id": shop_id, "shop_name": name, "api_key": api_key, "subscription": state}


def start_email_signup(
    conn: sqlite3.Connection,
    mailer: Mailer,
    *,
    email: str,
    shop_name: str,
    owner_name: str | None = None,
    owner_phone: str | None = None,
) -> dict:
    """Emails a 6-digit code. A new code replaces the earlier ones for that email."""
    email = normalise_email(email)
    name = _shop_name(shop_name)
    now = billing.now_utc()
    hour_ago = billing.iso(now - timedelta(hours=1))
    for_email = conn.execute(
        "SELECT COUNT(*) FROM signup_codes WHERE email = ? AND created_at >= ?", (email, hour_ago)
    ).fetchone()[0]
    if for_email >= CODES_PER_EMAIL_PER_HOUR:
        raise SignupError("Too many codes for this email. Try again in an hour.", 429)
    total = conn.execute(
        "SELECT COUNT(*) FROM signup_codes WHERE created_at >= ?", (hour_ago,)
    ).fetchone()[0]
    if total >= CODES_PER_HOUR:
        raise SignupError("Too many sign-ups right now. Try again in an hour.", 429)

    code = f"{secrets.randbelow(1_000_000):06d}"
    cur = conn.execute(
        """INSERT INTO signup_codes (email, code_hash, shop_name, owner_name, owner_phone,
               created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?)""",
        (
            email,
            _code_hash(email, code),
            name,
            _clean(owner_name, 80),
            _clean(owner_phone, 20),
            billing.iso(now),
            billing.iso(now + timedelta(minutes=CODE_MINUTES)),
        ),
    )
    try:
        mailer.send(
            email,
            f"Your Duka POS code: {code}",
            f"Your code to set up {name} on Duka POS is {code}.\n\n"
            f"It works for {CODE_MINUTES} minutes. If you did not ask for it, ignore this email.\n",
        )
    except Exception as e:
        # Not sent, so it must not count against the owner's limit.
        conn.execute("DELETE FROM signup_codes WHERE id = ?", (cur.lastrowid,))
        log.error("Sign-up code to %s not sent: %s", mask_email(email), e)
        raise SignupError("Could not send the email. Check the address and try again.", 502) from e
    log.info("Sign-up code sent to %s for %r", mask_email(email), name)
    return {"sent": True, "expires_in": CODE_MINUTES * 60}


def verify_email_signup(conn: sqlite3.Connection, vault: Vault, *, email: str, code: str) -> dict:
    """Creates the shop when [code] matches the latest code sent to [email]."""
    email = normalise_email(email)
    now = billing.iso(billing.now_utc())
    row = conn.execute(
        """SELECT * FROM signup_codes WHERE email = ? AND used_at IS NULL
           ORDER BY id DESC LIMIT 1""",
        (email,),
    ).fetchone()
    if row is None or row["expires_at"] < now:
        raise SignupError("That code has expired. Ask for a new one.")
    if row["attempts"] >= MAX_ATTEMPTS:
        raise SignupError("Too many wrong codes. Ask for a new one.", 429)
    if not same(row["code_hash"], _code_hash(email, code.strip())):
        conn.execute("UPDATE signup_codes SET attempts = attempts + 1 WHERE id = ?", (row["id"],))
        log.info("Wrong sign-up code for %s", mask_email(email))
        raise SignupError("That code is wrong. Check the email and try again.")
    # Mark it used first, so two quick taps can't make two shops.
    claimed = conn.execute(
        "UPDATE signup_codes SET used_at = ? WHERE id = ? AND used_at IS NULL", (now, row["id"])
    ).rowcount
    if not claimed:
        raise SignupError("That code was already used.")
    conn.execute(  # older codes for this email stop working too
        "UPDATE signup_codes SET used_at = ? WHERE email = ? AND used_at IS NULL", (now, email)
    )
    return sign_up(
        conn,
        vault,
        shop_name=row["shop_name"],
        owner_name=row["owner_name"],
        owner_email=email,
        owner_phone=row["owner_phone"],
        email_verified=True,
    )
