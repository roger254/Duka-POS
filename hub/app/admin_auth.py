"""Logins for the Duka POS admin dashboard (the people who run Duka POS, not shop staff).

Three things are needed to log in: email, password (bcrypt) and a 6-digit code from an
authenticator app (TOTP, RFC 6238: HMAC-SHA1, 30-second steps, 6 digits). A code is only
accepted once. Sessions are random cookies; only their SHA-256 is stored. They end after
30 minutes without use, or 8 hours after login, whichever comes first.

Guessing is limited: 5 wrong logins per email, and 50 overall, in 15 minutes. (Behind Caddy
every request seems to come from Caddy, so a per-address limit would not mean much.)
"""

import base64
import hashlib
import hmac
import secrets
import sqlite3
import struct
import time
from datetime import timedelta
from urllib.parse import quote

import bcrypt

from app.billing import iso, now_utc, parse
from app.keys import Vault, token_hash

TOTP_STEP = 30
TOTP_DIGITS = 6
IDLE_TIMEOUT = timedelta(minutes=30)
MAX_SESSION = timedelta(hours=8)
ATTEMPT_WINDOW = timedelta(minutes=15)
MAX_FAILS_PER_EMAIL = 5
MAX_FAILS_TOTAL = 50
MIN_PASSWORD = 12
ISSUER = "Duka POS Admin"


class AdminAuthError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


# ------------------------------------------------------------------ TOTP


def new_totp_secret() -> str:
    """Base32, 160 bits (the size RFC 4226 recommends), no padding."""
    return base64.b32encode(secrets.token_bytes(20)).decode("ascii").rstrip("=")


def totp_at(secret: str, step: int) -> str:
    key = base64.b32decode(secret + "=" * (-len(secret) % 8), casefold=True)
    digest = hmac.new(key, struct.pack(">Q", step), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    number = struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF
    return str(number % 10**TOTP_DIGITS).zfill(TOTP_DIGITS)


def totp_uri(secret: str, email: str) -> str:
    """otpauth:// link (authenticator apps also accept the secret typed in as a setup key)."""
    label = quote(f"{ISSUER}:{email}")
    return f"otpauth://totp/{label}?secret={secret}&issuer={quote(ISSUER)}&digits=6&period=30"


def matching_step(secret: str, code: str, now: float | None = None) -> int | None:
    """The time step the code belongs to (now, or one step either side for clock drift)."""
    code = code.strip().replace(" ", "")
    if len(code) != TOTP_DIGITS or not code.isdigit():
        return None
    current = int((time.time() if now is None else now) // TOTP_STEP)
    for step in (current - 1, current, current + 1):
        if hmac.compare_digest(totp_at(secret, step), code):
            return step
    return None


# ------------------------------------------------------------------ admins


def create_admin(conn: sqlite3.Connection, vault: Vault, email: str, password: str) -> str:
    """Adds an admin. Returns the authenticator secret (shown once)."""
    email = email.strip()
    if "@" not in email or len(email) > 254:
        raise AdminAuthError("Enter a valid email address")
    if len(password) < MIN_PASSWORD:
        raise AdminAuthError(f"Password must be at least {MIN_PASSWORD} characters")
    if len(password.encode("utf-8")) > 72:  # bcrypt's limit
        raise AdminAuthError("Password must be at most 72 bytes")
    if conn.execute("SELECT 1 FROM admins WHERE email = ?", (email,)).fetchone():
        raise AdminAuthError("That admin already exists")
    secret = new_totp_secret()
    pw_hash = bcrypt.hashpw(password.encode("utf-8"), bcrypt.gensalt(rounds=12)).decode("ascii")
    conn.execute(
        "INSERT INTO admins (email, password_hash, totp_secret_enc) VALUES (?, ?, ?)",
        (email, pw_hash, vault.seal(secret)),
    )
    return secret


def audit(
    conn: sqlite3.Connection,
    admin_id: int | None,
    action: str,
    *,
    shop_id: int | None = None,
    detail: str | None = None,
) -> None:
    conn.execute(
        "INSERT INTO admin_audit (admin_id, action, shop_id, detail, at) VALUES (?, ?, ?, ?, ?)",
        (admin_id, action, shop_id, detail, iso(now_utc())),
    )


# ------------------------------------------------------------------ login


def _too_many_fails(conn: sqlite3.Connection, email: str) -> bool:
    since = iso(now_utc() - ATTEMPT_WINDOW)
    conn.execute(
        "DELETE FROM admin_login_attempts WHERE attempted_at < ?",
        (iso(now_utc() - timedelta(days=30)),),
    )
    per_email = conn.execute(
        """SELECT COUNT(*) FROM admin_login_attempts
           WHERE email = ? AND ok = 0 AND attempted_at >= ?""",
        (email.lower(), since),
    ).fetchone()[0]
    total = conn.execute(
        "SELECT COUNT(*) FROM admin_login_attempts WHERE ok = 0 AND attempted_at >= ?", (since,)
    ).fetchone()[0]
    return per_email >= MAX_FAILS_PER_EMAIL or total >= MAX_FAILS_TOTAL


def _record(conn: sqlite3.Connection, email: str, ok: bool) -> None:
    conn.execute(
        "INSERT INTO admin_login_attempts (email, ok, attempted_at) VALUES (?, ?, ?)",
        (email.lower(), 1 if ok else 0, iso(now_utc())),
    )


# A real bcrypt hash of a random password, checked when the email is unknown, so a wrong
# email takes as long as a wrong password (no hint about which admins exist).
_DUMMY_HASH = bcrypt.hashpw(secrets.token_bytes(16), bcrypt.gensalt(rounds=12))


def login(
    conn: sqlite3.Connection, vault: Vault, email: str, password: str, code: str
) -> tuple[str, str]:
    """Checks all three. Returns (session cookie value, CSRF token). One error for all failures."""
    email = email.strip()[:254]
    if _too_many_fails(conn, email):
        raise AdminAuthError("Too many attempts. Wait 15 minutes and try again.", 429)
    row = conn.execute("SELECT * FROM admins WHERE email = ? AND disabled = 0", (email,)).fetchone()
    stored = row["password_hash"].encode("ascii") if row else _DUMMY_HASH
    pw_ok = bcrypt.checkpw(password.encode("utf-8")[:72], stored)
    step = matching_step(vault.open(row["totp_secret_enc"]), code) if row and pw_ok else None
    if row is None or not pw_ok or step is None or step <= row["totp_last_step"]:
        _record(conn, email, False)
        audit(conn, row["id"] if row else None, "login_failed", detail=email)
        raise AdminAuthError("Email, password or code is wrong.", 401)

    _record(conn, email, True)
    now = now_utc()
    token = secrets.token_urlsafe(32)
    csrf = secrets.token_urlsafe(32)
    conn.execute(
        "UPDATE admins SET totp_last_step = ?, last_login_at = ? WHERE id = ?",
        (step, iso(now), row["id"]),
    )
    conn.execute(
        """INSERT INTO admin_sessions (token_hash, admin_id, csrf, created_at, last_seen_at,
               expires_at) VALUES (?, ?, ?, ?, ?, ?)""",
        (token_hash(token), row["id"], csrf, iso(now), iso(now), iso(now + MAX_SESSION)),
    )
    audit(conn, row["id"], "login")
    return token, csrf


def session(conn: sqlite3.Connection, token: str | None, *, touch: bool = True) -> dict | None:
    """The admin for a session cookie, or None. Keeps an active session alive, except for
    automatic page refreshes (touch=False), so an open tab still logs out when left alone."""
    if not token:
        return None
    row = conn.execute(
        """SELECT s.*, a.email FROM admin_sessions s JOIN admins a ON a.id = s.admin_id
           WHERE s.token_hash = ? AND a.disabled = 0""",
        (token_hash(token),),
    ).fetchone()
    if row is None:
        return None
    now = now_utc()
    if now >= parse(row["expires_at"]) or now - parse(row["last_seen_at"]) >= IDLE_TIMEOUT:
        conn.execute("DELETE FROM admin_sessions WHERE token_hash = ?", (row["token_hash"],))
        return None
    if touch:
        conn.execute(
            "UPDATE admin_sessions SET last_seen_at = ? WHERE token_hash = ?",
            (iso(now), row["token_hash"]),
        )
    return {"admin_id": row["admin_id"], "email": row["email"], "csrf": row["csrf"]}


def logout(conn: sqlite3.Connection, token: str | None) -> None:
    if token:
        conn.execute("DELETE FROM admin_sessions WHERE token_hash = ?", (token_hash(token),))
