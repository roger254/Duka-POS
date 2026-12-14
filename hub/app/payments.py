"""M-Pesa payments: start an STK push, record Safaricom's callback, report status.

The till never talks to Safaricom itself. It asks the Hub (with its shop API key),
the Hub uses that shop's own encrypted M-Pesa credentials, and Safaricom reports the
result to the Hub's public callback URL. The till then asks the Hub for the status.
"""

import json
import sqlite3
from datetime import UTC, datetime, timedelta

from app.daraja import DarajaAccount, DarajaClient, DarajaError, normalise_phone
from app.keys import Vault, new_token, token_hash

# Biggest single M-Pesa payment we allow. VERIFY AGAINST OFFICIAL DOCS: Safaricom
# M-Pesa transaction limits (per transaction, per day) before go-live.
MAX_AMOUNT = 250_000

# ResultCodes with a known meaning (from guides; VERIFY AGAINST OFFICIAL DOCS:
# Daraja M-Pesa Express result codes). Anything else non-zero = failed.
CANCELLED_CODES = {1032}  # customer pressed Cancel on the prompt

# If no callback has arrived after this long, ask Safaricom directly.
QUERY_AFTER = timedelta(seconds=45)

# Path of the public callback. Guides report that Safaricom silently drops callback
# URLs containing "mpesa"/"safaricom", so the path avoids those words.
CALLBACK_PATH = "/v1/payments/callback"


class PaymentError(Exception):
    """Something the till should show the cashier. `status` = HTTP status to return."""

    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def create_shop(conn: sqlite3.Connection, vault: Vault, name: str) -> tuple[int, str]:
    """Adds a shop. Returns (shop id, API key). The key is shown ONCE; only its hash is kept."""
    api_key = new_token("dk")
    callback_secret = new_token("cb")
    cur = conn.execute(
        """INSERT INTO shops (name, api_key_hash, callback_secret_hash, callback_secret_enc)
           VALUES (?, ?, ?, ?)""",
        (
            name.strip(),
            token_hash(api_key),
            token_hash(callback_secret),
            vault.seal(callback_secret),
        ),
    )
    return int(cur.lastrowid), api_key


def rotate_callback_secret(conn: sqlite3.Connection, vault: Vault, shop_id: int) -> bool:
    """Gives a shop a new callback secret (e.g. if the old one leaked into a log).
    Payments started before this keep their old callback URL, so their callbacks are
    ignored; the status query still settles them."""
    secret = new_token("cb")
    cur = conn.execute(
        "UPDATE shops SET callback_secret_hash = ?, callback_secret_enc = ? WHERE id = ?",
        (token_hash(secret), vault.seal(secret), shop_id),
    )
    return cur.rowcount == 1


def set_daraja(
    conn: sqlite3.Connection,
    vault: Vault,
    shop_id: int,
    *,
    environment: str,
    account_type: str,
    shortcode: str,
    party_b: str,
    consumer_key: str,
    consumer_secret: str,
    passkey: str,
) -> None:
    """Saves (or replaces) a shop's M-Pesa account, encrypting the three secrets."""
    conn.execute(
        """INSERT INTO daraja_configs
             (shop_id, environment, account_type, shortcode, party_b,
              consumer_key_enc, consumer_secret_enc, passkey_enc, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT (shop_id) DO UPDATE SET
             environment = excluded.environment, account_type = excluded.account_type,
             shortcode = excluded.shortcode, party_b = excluded.party_b,
             consumer_key_enc = excluded.consumer_key_enc,
             consumer_secret_enc = excluded.consumer_secret_enc,
             passkey_enc = excluded.passkey_enc, updated_at = excluded.updated_at""",
        (
            shop_id,
            environment,
            account_type,
            shortcode,
            party_b,
            vault.seal(consumer_key),
            vault.seal(consumer_secret),
            vault.seal(passkey),
            _now(),
        ),
    )


class Payments:
    def __init__(
        self, conn: sqlite3.Connection, vault: Vault | None, daraja: DarajaClient, public_url: str
    ):
        self.conn = conn
        self.vault = vault
        self.daraja = daraja
        self.public_url = public_url

    # ------------------------------------------------------------------ start

    def start(self, shop_id: int, *, sale_ref: str, amount: int, phone: str) -> dict:
        number = normalise_phone(phone)
        if number is None:
            raise PaymentError("Enter a Safaricom number like 0712 345678.")
        if not 1 <= amount <= MAX_AMOUNT:
            raise PaymentError(f"M-Pesa amount must be between KES 1 and KES {MAX_AMOUNT:,}.")
        if not self.public_url.startswith("https://"):
            raise PaymentError("The Hub has no public https address for M-Pesa replies.", 503)
        account, secret = self._account(shop_id)

        try:
            accepted = self.daraja.stk_push(
                account,
                amount=amount,
                phone=number,
                reference=sale_ref,
                description="Duka POS",
                callback_url=f"{self.public_url}{CALLBACK_PATH}/{secret}",
            )
        except DarajaError as e:
            raise PaymentError(e.message, 502) from e

        cur = self.conn.execute(
            """INSERT INTO stk_requests
                 (shop_id, sale_ref, amount, phone, merchant_request_id, checkout_request_id)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (
                shop_id,
                sale_ref,
                amount,
                number,
                accepted.merchant_request_id,
                accepted.checkout_request_id,
            ),
        )
        return self._view(self._row(shop_id, int(cur.lastrowid))) | {
            "customer_message": accepted.customer_message
        }

    # ------------------------------------------------------------------ status

    def status(self, shop_id: int, request_id: int) -> dict:
        row = self._row(shop_id, request_id)
        if row["status"] == "pending" and self._older_than(row["created_at"], QUERY_AFTER):
            # The callback may be lost (tunnel down, Safaricom delay): ask directly.
            try:
                account, _ = self._account(shop_id)
                result = self.daraja.query(account, row["checkout_request_id"])
            except (DarajaError, PaymentError):
                result = None
            if result is not None and result.result_code is not None:
                self._finish(row["id"], result.result_code, result.result_desc, {})
                row = self._row(shop_id, request_id)
        return self._view(row)

    # ------------------------------------------------------------------ callback

    def callback(self, secret: str, body: dict) -> None:
        """Records Safaricom's answer. Never raises for bad input: the reply to
        Safaricom is always "accepted", and anything odd is kept for the owner."""
        shop = self.conn.execute(
            "SELECT id FROM shops WHERE callback_secret_hash = ?", (token_hash(secret),)
        ).fetchone()
        if shop is None:
            return  # not a real shop URL: ignore (nothing stored, nothing revealed)

        stk = (body.get("Body") or {}).get("stkCallback") or {}
        checkout_id = stk.get("CheckoutRequestID")
        row = None
        if checkout_id:
            row = self.conn.execute(
                "SELECT * FROM stk_requests WHERE shop_id = ? AND checkout_request_id = ?",
                (shop["id"], checkout_id),
            ).fetchone()
        try:
            code = int(stk["ResultCode"])
        except (KeyError, TypeError, ValueError):
            code = None
        if row is None or code is None:
            self.conn.execute(
                """INSERT INTO unmatched_payments (shop_id, checkout_request_id, body)
                   VALUES (?, ?, ?)""",
                (shop["id"], checkout_id, json.dumps(body)[:20_000]),
            )
            return
        meta = {
            item.get("Name"): item.get("Value")
            for item in ((stk.get("CallbackMetadata") or {}).get("Item") or [])
            if isinstance(item, dict)
        }
        if self._finish(row["id"], code, str(stk.get("ResultDesc", "")), meta):
            return
        # Already final (e.g. settled by a status query before this callback arrived).
        # Same outcome: fill in the receipt details the query can't give us.
        # Different outcome: never overwrite, keep it for the owner to look at.
        filled = self.conn.execute(
            """UPDATE stk_requests SET mpesa_receipt = COALESCE(mpesa_receipt, ?),
                 paid_amount = COALESCE(paid_amount, ?), paid_phone = COALESCE(paid_phone, ?),
                 updated_at = ?
               WHERE id = ? AND status = ?""",
            (
                _text(meta.get("MpesaReceiptNumber")),
                _int(meta.get("Amount")),
                _text(meta.get("PhoneNumber")),
                _now(),
                row["id"],
                _status_for(code),
            ),
        ).rowcount
        if not filled:
            self.conn.execute(
                """INSERT INTO unmatched_payments (shop_id, checkout_request_id, body)
                   VALUES (?, ?, ?)""",
                (shop["id"], checkout_id, json.dumps(body)[:20_000]),
            )

    def _finish(self, request_id: int, code: int, desc: str, meta: dict) -> bool:
        """Settles a pending request. Returns False if it was already final."""
        status = _status_for(code)
        # Only a pending request changes: a repeated or late callback can't overwrite
        # a final answer (Safaricom may send the same callback more than once).
        return (
            self.conn.execute(
                """UPDATE stk_requests SET status = ?, result_code = ?, result_desc = ?,
                 mpesa_receipt = ?, paid_amount = ?, paid_phone = ?, updated_at = ?
               WHERE id = ? AND status = 'pending'""",
                (
                    status,
                    code,
                    desc[:200],
                    _text(meta.get("MpesaReceiptNumber")),
                    _int(meta.get("Amount")),
                    _text(meta.get("PhoneNumber")),
                    _now(),
                    request_id,
                ),
            ).rowcount
            == 1
        )

    # ------------------------------------------------------------------ helpers

    def _account(self, shop_id: int) -> tuple[DarajaAccount, str]:
        if self.vault is None:
            raise PaymentError("M-Pesa is switched off on this Hub.", 503)
        row = self.conn.execute(
            """SELECT d.*, s.callback_secret_enc FROM daraja_configs d
               JOIN shops s ON s.id = d.shop_id WHERE d.shop_id = ?""",
            (shop_id,),
        ).fetchone()
        if row is None:
            raise PaymentError("M-Pesa is not set up for this shop yet.", 409)
        account = DarajaAccount(
            environment=row["environment"],
            account_type=row["account_type"],
            shortcode=row["shortcode"],
            party_b=row["party_b"],
            consumer_key=self.vault.open(row["consumer_key_enc"]),
            consumer_secret=self.vault.open(row["consumer_secret_enc"]),
            passkey=self.vault.open(row["passkey_enc"]),
        )
        return account, self.vault.open(row["callback_secret_enc"])

    def _row(self, shop_id: int, request_id: int) -> sqlite3.Row:
        # shop_id in the WHERE: one shop can never read another shop's payments.
        row = self.conn.execute(
            "SELECT * FROM stk_requests WHERE id = ? AND shop_id = ?", (request_id, shop_id)
        ).fetchone()
        if row is None:
            raise PaymentError("No such payment request.", 404)
        return row

    @staticmethod
    def _older_than(created_at: str, age: timedelta) -> bool:
        created = datetime.strptime(created_at, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
        return datetime.now(UTC) - created >= age

    @staticmethod
    def _view(row: sqlite3.Row) -> dict:
        """What the till sees. Never includes credentials or the callback secret."""
        return {
            "request_id": row["id"],
            "sale_ref": row["sale_ref"],
            "amount": row["amount"],
            "phone": row["phone"],
            "status": row["status"],
            "result_code": row["result_code"],
            "result_desc": row["result_desc"],
            "mpesa_receipt": row["mpesa_receipt"],
            "paid_amount": row["paid_amount"],
        }


def _status_for(code: int) -> str:
    return "paid" if code == 0 else "cancelled" if code in CANCELLED_CODES else "failed"


def _text(v) -> str | None:
    return None if v is None else str(v)[:40]


def _int(v) -> int | None:
    try:
        return None if v is None else int(float(v))
    except (TypeError, ValueError):
        return None
