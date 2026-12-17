"""Shops paying their Duka POS subscription by M-Pesa (website / desktop app only).

The money goes to Duka POS's own paybill or till, NOT the shop's: the account comes from
HUB_BILLING_MPESA_* in the server's .env. The flow is the same as a sale's STK push
(app.payments): prompt the owner's phone, wait for Safaricom's callback (or ask after
45 seconds), and when it is paid in full extend the subscription with billing.extend().

The Android app from Google Play never calls this: Play's payments policy requires Play
Billing there. VERIFY AGAINST OFFICIAL DOCS: Google Play Payments policy.
"""

import logging
import sqlite3
from datetime import UTC, datetime

from app import billing
from app.config import Settings
from app.daraja import BASE_URLS, DarajaAccount, DarajaClient, DarajaError, normalise_phone
from app.keys import token_hash
from app.payments import QUERY_AFTER, PaymentError, _int, _status_for, _text

log = logging.getLogger("duka_hub.billing")

# Kept apart from the shops' callback path, and without "mpesa"/"safaricom" in it
# (see app.payments.CALLBACK_PATH).
BILLING_CALLBACK_PATH = "/v1/billing/callback"

# One waiting prompt per shop at a time, so a stuck button can't flood the owner's phone.
PENDING_WINDOW_SECONDS = 120


def account_from_settings(s: Settings) -> DarajaAccount | None:
    """Duka POS's own M-Pesa account, or None while it isn't configured."""
    needed = (
        s.billing_mpesa_shortcode,
        s.billing_mpesa_consumer_key,
        s.billing_mpesa_consumer_secret,
        s.billing_mpesa_passkey,
        s.billing_callback_secret,
    )
    if not all(needed):
        return None
    if s.billing_mpesa_environment not in BASE_URLS or s.billing_mpesa_type not in (
        "paybill",
        "till",
    ):
        log.warning("HUB_BILLING_MPESA_ENVIRONMENT or _TYPE is wrong: paying by M-Pesa is off")
        return None
    return DarajaAccount(
        environment=s.billing_mpesa_environment,
        account_type=s.billing_mpesa_type,
        shortcode=s.billing_mpesa_shortcode,
        party_b=s.billing_mpesa_party_b or s.billing_mpesa_shortcode,
        consumer_key=s.billing_mpesa_consumer_key,
        consumer_secret=s.billing_mpesa_consumer_secret,
        passkey=s.billing_mpesa_passkey,
    )


def payable_plans(conn: sqlite3.Connection) -> list[dict]:
    """Active plans that have a price (prices are set in the dashboard)."""
    rows = conn.execute(
        """SELECT code, name, period, price_cents, max_devices FROM plans
           WHERE active = 1 AND price_cents IS NOT NULL ORDER BY period, price_cents"""
    ).fetchall()
    return [
        {
            "code": r["code"],
            "name": r["name"],
            "period": r["period"],
            "price": _shillings(r["price_cents"]),
            "max_devices": r["max_devices"],
        }
        for r in rows
    ]


def _shillings(cents: int) -> int:
    """M-Pesa takes whole shillings: a price with cents is rounded up."""
    return (cents + 99) // 100


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _age_seconds(created_at: str) -> float:
    created = datetime.strptime(created_at, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    return (datetime.now(UTC) - created).total_seconds()


class SubscriptionPay:
    def __init__(
        self,
        conn: sqlite3.Connection,
        daraja: DarajaClient,
        account: DarajaAccount | None,
        *,
        public_url: str,
        callback_secret: str,
    ):
        self.conn = conn
        self.daraja = daraja
        self.account = account
        self.public_url = public_url
        self.callback_secret = callback_secret

    def _ready(self) -> DarajaAccount:
        if self.account is None:
            raise PaymentError("Paying by M-Pesa isn't set up on this Hub yet.", 503)
        if not self.public_url.startswith("https://"):
            raise PaymentError("The Hub has no public https address for M-Pesa replies.", 503)
        return self.account

    # ------------------------------------------------------------------ start

    def start(self, shop_id: int, *, plan_code: str, phone: str) -> dict:
        account = self._ready()
        number = normalise_phone(phone)
        if number is None:
            raise PaymentError("Enter a Safaricom number like 0712 345678.")
        plan = self.conn.execute(
            "SELECT * FROM plans WHERE code = ? AND active = 1 AND price_cents IS NOT NULL",
            (plan_code,),
        ).fetchone()
        if plan is None:
            raise PaymentError("That plan can't be paid for right now.", 404)
        waiting = self.conn.execute(
            """SELECT created_at FROM subscription_stk WHERE shop_id = ? AND status = 'pending'
               ORDER BY id DESC LIMIT 1""",
            (shop_id,),
        ).fetchone()
        if waiting is not None and _age_seconds(waiting["created_at"]) < PENDING_WINDOW_SECONDS:
            raise PaymentError("A payment prompt is already waiting on the phone.", 409)

        amount = _shillings(plan["price_cents"])
        try:
            accepted = self.daraja.stk_push(
                account,
                amount=amount,
                phone=number,
                reference=f"DUKA{shop_id}",
                description="Subscription",
                callback_url=f"{self.public_url}{BILLING_CALLBACK_PATH}/{self.callback_secret}",
            )
        except DarajaError as e:
            raise PaymentError(e.message, 502) from e
        cur = self.conn.execute(
            """INSERT INTO subscription_stk (shop_id, plan_id, amount, phone,
                   merchant_request_id, checkout_request_id)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (
                shop_id,
                plan["id"],
                amount,
                number,
                accepted.merchant_request_id,
                accepted.checkout_request_id,
            ),
        )
        log.info("Subscription prompt sent: shop %s, plan %s, KES %s", shop_id, plan_code, amount)
        return self._view(self._row(shop_id, int(cur.lastrowid)))

    # ------------------------------------------------------------------ status

    def status(self, shop_id: int, request_id: int) -> dict:
        row = self._row(shop_id, request_id)
        if row["status"] == "pending" and self.account is not None:
            if _age_seconds(row["created_at"]) >= QUERY_AFTER.total_seconds():
                try:
                    result = self.daraja.query(self.account, row["checkout_request_id"])
                except DarajaError:
                    result = None
                if result is not None and result.result_code is not None:
                    self._settle(row, result.result_code, result.result_desc, {})
                    row = self._row(shop_id, request_id)
        return self._view(row)

    # ------------------------------------------------------------------ callback

    def callback(self, secret: str, body: dict) -> None:
        """Records Safaricom's answer. Never raises: the reply is always "accepted"."""
        if not self.callback_secret or token_hash(secret) != token_hash(self.callback_secret):
            return
        stk = (body.get("Body") or {}).get("stkCallback") or {}
        checkout_id = stk.get("CheckoutRequestID")
        row = None
        if checkout_id:
            row = self.conn.execute(
                "SELECT * FROM subscription_stk WHERE checkout_request_id = ?", (checkout_id,)
            ).fetchone()
        try:
            code = int(stk["ResultCode"])
        except (KeyError, TypeError, ValueError):
            code = None
        if row is None or code is None:
            log.warning("Subscription callback that matches no prompt: %s", checkout_id)
            return
        meta = {
            item.get("Name"): item.get("Value")
            for item in ((stk.get("CallbackMetadata") or {}).get("Item") or [])
            if isinstance(item, dict)
        }
        self._settle(row, code, str(stk.get("ResultDesc", "")), meta)

    # ------------------------------------------------------------------ settle

    def _settle(self, row: sqlite3.Row, code: int, desc: str, meta: dict) -> None:
        """Final answer for a prompt; extends the subscription once when paid in full."""
        status = _status_for(code)
        self.conn.execute(
            """UPDATE subscription_stk SET status = ?, result_code = ?, result_desc = ?,
                   updated_at = ? WHERE id = ? AND status = 'pending'""",
            (status, code, desc[:200], _now(), row["id"]),
        )
        # A late callback after a status query: fill in the receipt details.
        self.conn.execute(
            """UPDATE subscription_stk SET mpesa_receipt = COALESCE(mpesa_receipt, ?),
                   paid_amount = COALESCE(paid_amount, ?), updated_at = ?
               WHERE id = ? AND status = ?""",
            (
                _text(meta.get("MpesaReceiptNumber")),
                _int(meta.get("Amount")),
                _now(),
                row["id"],
                status,
            ),
        )
        fresh = self.conn.execute(
            "SELECT * FROM subscription_stk WHERE id = ?", (row["id"],)
        ).fetchone()
        if fresh["status"] != "paid" or fresh["extended_at"] is not None:
            return
        if fresh["paid_amount"] is not None and fresh["paid_amount"] < fresh["amount"]:
            log.warning(
                "Subscription prompt %s paid KES %s of %s: not extended, check it by hand",
                fresh["id"],
                fresh["paid_amount"],
                fresh["amount"],
            )
            return
        # Claim it first, so a callback and a status query at the same moment can't both extend.
        claimed = self.conn.execute(
            "UPDATE subscription_stk SET extended_at = ? WHERE id = ? AND extended_at IS NULL",
            (_now(), fresh["id"]),
        ).rowcount
        if not claimed:
            return
        plan = self.conn.execute(
            "SELECT code FROM plans WHERE id = ?", (fresh["plan_id"],)
        ).fetchone()
        try:
            billing.extend(
                self.conn,
                fresh["shop_id"],
                source="mpesa",
                # The checkout id is known from the start; the receipt may only come later.
                reference=f"stk:{fresh['checkout_request_id']}",
                amount_cents=fresh["amount"] * 100,
                plan_code=plan["code"],
                note=f"M-Pesa {fresh['mpesa_receipt'] or '(receipt pending)'}",
            )
        except Exception:
            # Let the next callback or status check try again.
            self.conn.execute(
                "UPDATE subscription_stk SET extended_at = NULL WHERE id = ?", (fresh["id"],)
            )
            log.exception("Subscription prompt %s paid but not extended", fresh["id"])
            return
        log.info("Subscription paid: shop %s, plan %s", fresh["shop_id"], plan["code"])

    # ------------------------------------------------------------------ helpers

    def _row(self, shop_id: int, request_id: int) -> sqlite3.Row:
        row = self.conn.execute(
            "SELECT * FROM subscription_stk WHERE id = ? AND shop_id = ?", (request_id, shop_id)
        ).fetchone()
        if row is None:
            raise PaymentError("No such payment request.", 404)
        return row

    @staticmethod
    def _view(row: sqlite3.Row) -> dict:
        return {
            "request_id": row["id"],
            "amount": row["amount"],
            "phone": row["phone"],
            "status": row["status"],
            "result_desc": row["result_desc"],
            "mpesa_receipt": row["mpesa_receipt"],
            "extended": row["extended_at"] is not None,
        }
