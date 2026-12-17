"""Owner sign-in for the billing website (/pay): a 6-digit code sent to the shop's owner email.

No passwords: the owner proves they read that inbox. The same answer is given whether or not
the email has a shop, so the page can't be used to find out who uses Duka POS.
Sessions are short (30 minutes idle, 2 hours at most) and only cover paying.
"""

import logging
import secrets
import sqlite3
from datetime import timedelta

from app import billing
from app.keys import same, token_hash
from app.mailer import Mailer
from app.signup import SignupError, mask_email, normalise_email

log = logging.getLogger("duka_hub.owner")

CODE_MINUTES = 15
CODES_PER_EMAIL_PER_HOUR = 3
CODES_PER_HOUR = 60
MAX_ATTEMPTS = 5
IDLE_TIMEOUT = timedelta(minutes=30)
MAX_SESSION = timedelta(hours=2)


class OwnerAuthError(SignupError):
    """Shown on the page as is."""


def _code_hash(email: str, code: str) -> str:
    return token_hash(f"owner:{email}:{code}")


def shops_for(conn: sqlite3.Connection, email: str) -> list[sqlite3.Row]:
    return conn.execute(
        "SELECT id, name FROM shops WHERE lower(owner_email) = ? AND active = 1 ORDER BY name",
        (email,),
    ).fetchall()


def start_login(conn: sqlite3.Connection, mailer: Mailer, raw_email: str) -> str:
    """Emails a code when [raw_email] owns a shop. Returns the cleaned email either way."""
    email = normalise_email(raw_email)
    now = billing.now_utc()
    hour_ago = billing.iso(now - timedelta(hours=1))
    for_email = conn.execute(
        "SELECT COUNT(*) FROM owner_codes WHERE email = ? AND created_at >= ?", (email, hour_ago)
    ).fetchone()[0]
    total = conn.execute(
        "SELECT COUNT(*) FROM owner_codes WHERE created_at >= ?", (hour_ago,)
    ).fetchone()[0]
    if for_email >= CODES_PER_EMAIL_PER_HOUR or total >= CODES_PER_HOUR:
        raise OwnerAuthError("Too many codes right now. Try again in an hour.", 429)
    # Counted even when no email is sent, so the limits look the same for every address.
    code = f"{secrets.randbelow(1_000_000):06d}"
    cur = conn.execute(
        "INSERT INTO owner_codes (email, code_hash, created_at, expires_at) VALUES (?, ?, ?, ?)",
        (
            email,
            _code_hash(email, code),
            billing.iso(now),
            billing.iso(now + timedelta(minutes=CODE_MINUTES)),
        ),
    )
    if not shops_for(conn, email):
        log.info("Billing sign-in asked for %s: no shop, nothing sent", mask_email(email))
        return email
    try:
        mailer.send(
            email,
            f"Your Duka POS sign-in code: {code}",
            f"Your code to sign in and pay your Duka POS subscription is {code}.\n\n"
            f"It works for {CODE_MINUTES} minutes. If you did not ask for it, ignore this email.\n",
        )
    except Exception as e:
        conn.execute("DELETE FROM owner_codes WHERE id = ?", (cur.lastrowid,))
        log.error("Billing sign-in code to %s not sent: %s", mask_email(email), e)
        raise OwnerAuthError("Could not send the email. Try again later.", 502) from e
    log.info("Billing sign-in code sent to %s", mask_email(email))
    return email


def verify_login(conn: sqlite3.Connection, raw_email: str, code: str) -> tuple[str, str]:
    """Returns (session cookie value, CSRF token) when [code] is right."""
    email = normalise_email(raw_email)
    now = billing.now_utc()
    row = conn.execute(
        "SELECT * FROM owner_codes WHERE email = ? AND used_at IS NULL ORDER BY id DESC LIMIT 1",
        (email,),
    ).fetchone()
    if row is None or row["expires_at"] < billing.iso(now):
        raise OwnerAuthError("That code has expired. Ask for a new one.")
    if row["attempts"] >= MAX_ATTEMPTS:
        raise OwnerAuthError("Too many wrong codes. Ask for a new one.", 429)
    if not same(row["code_hash"], _code_hash(email, code.strip())) or not shops_for(conn, email):
        conn.execute("UPDATE owner_codes SET attempts = attempts + 1 WHERE id = ?", (row["id"],))
        raise OwnerAuthError("That code is wrong. Check the email and try again.")
    claimed = conn.execute(
        "UPDATE owner_codes SET used_at = ? WHERE id = ? AND used_at IS NULL",
        (billing.iso(now), row["id"]),
    ).rowcount
    if not claimed:
        raise OwnerAuthError("That code was already used.")
    token, csrf = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
    conn.execute(
        """INSERT INTO owner_sessions (token_hash, email, csrf, created_at, last_seen_at,
               expires_at) VALUES (?, ?, ?, ?, ?, ?)""",
        (
            token_hash(token),
            email,
            csrf,
            billing.iso(now),
            billing.iso(now),
            billing.iso(now + MAX_SESSION),
        ),
    )
    log.info("Owner %s signed in to pay", mask_email(email))
    return token, csrf


def session(conn: sqlite3.Connection, token: str | None, *, touch: bool = True) -> dict | None:
    if not token:
        return None
    row = conn.execute(
        "SELECT * FROM owner_sessions WHERE token_hash = ?", (token_hash(token),)
    ).fetchone()
    if row is None:
        return None
    now = billing.now_utc()
    idle = now - billing.parse(row["last_seen_at"]) >= IDLE_TIMEOUT
    if now >= billing.parse(row["expires_at"]) or idle:
        conn.execute("DELETE FROM owner_sessions WHERE token_hash = ?", (row["token_hash"],))
        return None
    if touch:
        conn.execute(
            "UPDATE owner_sessions SET last_seen_at = ? WHERE token_hash = ?",
            (billing.iso(now), row["token_hash"]),
        )
    return {"email": row["email"], "csrf": row["csrf"]}


def logout(conn: sqlite3.Connection, token: str | None) -> None:
    if token:
        conn.execute("DELETE FROM owner_sessions WHERE token_hash = ?", (token_hash(token),))
