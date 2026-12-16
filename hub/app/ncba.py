"""NCBA paybill-level payment notifications ("IPN").

When someone pays a shop's NCBA till or paybill, NCBA POSTs the payment (JSON) to the
shop's notification URL on this Hub. We check who sent it, store it once, and answer
{"ResultCode": "0"} (or "1" when we refuse it). NCBA only logs our answer.

From NCBA's "Paybill-Level Push Notifications Service Guide" (2023): the body fields,
the Hash formula and the response shape. Still to confirm with NCBA (docs/NCBA_Plan.md):
which fields go into the Hash for NCBA Till (880100) payloads, and their retry policy.
Until then a notification whose Hash does not match is still stored, flagged hash_ok = 0,
as long as the URL secret, Username and Password are right.
"""

import base64
import hashlib
import logging
import secrets
import sqlite3
import string
from decimal import Decimal, InvalidOperation

from app.keys import Vault, new_token, same, token_hash

log = logging.getLogger("duka_hub.ncba")

IPN_PATH = "/v1/payments/ncba"

# Letters and digits only: these are copied by hand onto NCBA's letter.
_ALPHANUMERIC = string.ascii_letters + string.digits


def _random_text(length: int) -> str:
    return "".join(secrets.choice(_ALPHANUMERIC) for _ in range(length))


def set_ipn_credentials(
    conn: sqlite3.Connection, vault: Vault, shop_id: int, public_url: str
) -> dict[str, str] | None:
    """New notification URL, Username, Password and Secret Key for a shop.

    Returns them once (for the letter to NCBA) or None if the shop doesn't exist.
    Running it again replaces them: the old ones stop working, so NCBA needs a new letter.
    """
    if conn.execute("SELECT 1 FROM shops WHERE id = ?", (shop_id,)).fetchone() is None:
        return None
    url_secret = new_token("ncba")
    username = f"dukapos{shop_id}{_random_text(6)}"
    password = _random_text(32)
    secret_key = _random_text(40)  # NCBA allows at most 50 characters
    conn.execute(
        """INSERT INTO ncba_configs (shop_id, url_secret_hash, url_secret_enc, ipn_username,
               ipn_password_hash, ipn_secret_enc)
           VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT (shop_id) DO UPDATE SET
               url_secret_hash = excluded.url_secret_hash,
               url_secret_enc = excluded.url_secret_enc,
               ipn_username = excluded.ipn_username,
               ipn_password_hash = excluded.ipn_password_hash,
               ipn_secret_enc = excluded.ipn_secret_enc,
               updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')""",
        (
            shop_id,
            token_hash(url_secret),
            vault.seal(url_secret),
            username,
            token_hash(password),
            vault.seal(secret_key),
        ),
    )
    return {
        "url": f"{public_url}{IPN_PATH}/{url_secret}",
        "username": username,
        "password": password,
        "secret_key": secret_key,
    }


def expected_hash(secret_key: str, body: dict) -> str:
    """NCBA's Hash: base64 of the lowercase hex SHA-256 of the fields joined, then "1".

    Order from NCBA's Java sample: secretKey + TransType + TransID + TransTime +
    TransAmount + CreditAccount (BusinessShortCode) + BillRefNumber + Mobile + Name + "1".
    VERIFY AGAINST OFFICIAL DOCS: NCBA Paybill-Level Push Notifications Service Guide
    (field order for NCBA Till payloads, which also carry FTRef and Narrative).
    """
    fields = ("TransType", "TransID", "TransTime", "TransAmount", "BusinessShortCode")
    joined = secret_key + "".join(_text(body.get(f)) for f in fields)
    joined += _text(body.get("BillRefNumber")) + _text(body.get("Mobile"))
    joined += _text(body.get("name")) + "1"
    hex_digest = hashlib.sha256(joined.encode("utf-8")).hexdigest()
    return base64.b64encode(hex_digest.encode("ascii")).decode("ascii")


def amount_to_cents(raw) -> int | None:
    """ "10.00" / "2.0" / "150" -> cents. None if not a positive amount with at most 2 decimals."""
    try:
        value = Decimal(str(raw).strip())
    except (InvalidOperation, ValueError):
        return None
    cents = value * 100
    if not value.is_finite() or value <= 0 or cents != cents.to_integral_value():
        return None
    return int(cents)


class NcbaIpn:
    """Receives one notification. Every refusal is logged without any secret."""

    def __init__(self, conn: sqlite3.Connection, vault: Vault):
        self.conn = conn
        self.vault = vault

    def receive(self, url_secret: str, body: dict) -> bool:
        """True = accepted (new or a repeat). False = refused."""
        cfg = self.conn.execute(
            "SELECT * FROM ncba_configs WHERE url_secret_hash = ?", (token_hash(url_secret),)
        ).fetchone()
        if cfg is None:
            log.warning("ncba: notification on an unknown URL, refused")
            return False
        shop_id = cfg["shop_id"]
        username = _text(body.get("Username"))
        password = _text(body.get("Password"))
        if not (
            same(username, cfg["ipn_username"])
            and same(token_hash(password), cfg["ipn_password_hash"])
        ):
            log.warning("ncba: wrong Username or Password for shop %s, refused", shop_id)
            return False

        trans_id = _text(body.get("TransID")).strip()
        cents = amount_to_cents(body.get("TransAmount"))
        if not trans_id or len(trans_id) > 40 or cents is None:
            log.warning("ncba: notification for shop %s without a usable TransID/amount", shop_id)
            return False

        secret_key = self.vault.open(cfg["ipn_secret_enc"])
        hash_ok = same(expected_hash(secret_key, body), _text(body.get("Hash")))
        if not hash_ok:
            log.warning(
                "ncba: Hash mismatch for shop %s, %s stored as unverified", shop_id, trans_id
            )

        cur = self.conn.execute(
            """INSERT INTO received_payments (shop_id, provider, trans_id, ft_ref, trans_type,
                   amount_cents, short_code, bill_ref, narrative, phone, payer_name, trans_time,
                   hash_ok)
               VALUES (?, 'ncba', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT (provider, trans_id) DO NOTHING""",
            (
                shop_id,
                trans_id,
                _short(body.get("FTRef")),
                _short(body.get("TransType")),
                cents,
                _short(body.get("BusinessShortCode")),
                _short(body.get("BillRefNumber")),
                _short(body.get("Narrative")),
                _short(body.get("Mobile")),
                _short(body.get("name")),
                _short(body.get("TransTime")),
                1 if hash_ok else 0,
            ),
        )
        if cur.rowcount == 0:
            log.info("ncba: %s for shop %s was already stored (repeat)", trans_id, shop_id)
        return True


def _text(v) -> str:
    return "" if v is None else str(v)


def _short(v, limit: int = 120) -> str | None:
    """Optional text field, trimmed to a sane size (the body is not trusted)."""
    if v is None:
        return None
    s = str(v).strip()
    return s[:limit] or None
