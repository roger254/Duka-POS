"""Safaricom Daraja client: OAuth token, M-Pesa Express (STK push) and status query.

What is VERIFIED here and how:
  * OAuth: GET {base}/oauth/v1/generate?grant_type=client_credentials with HTTP Basic
    (consumer key:secret) -> 200 {"access_token", "expires_in": "3599"}.
    Checked live against the sandbox on 2026-12-14.
  * STK query: POST {base}/mpesa/stkpushquery/v1/query {BusinessShortCode, Password,
    Timestamp, CheckoutRequestID}. A made-up ID returned HTTP 500
    {"requestId", "errorCode": "500.001.1001", "errorMessage": "The transaction does not Exist"},
    which also shows our Password/Timestamp are accepted. Checked live 2026-12-14.
Everything else (STK push body, its response, callback body, result codes) is from
third-party guides because the official portal could not be fetched:
VERIFY AGAINST OFFICIAL DOCS: Daraja M-Pesa Express (STK Push) and STK Query.
"""

import base64
import time
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta, timezone

import httpx

BASE_URLS = {
    "sandbox": "https://sandbox.safaricom.co.ke",
    "production": "https://api.safaricom.co.ke",  # VERIFY AGAINST OFFICIAL DOCS: Daraja go-live
}

# Daraja timestamps are Kenyan local time (EAT, UTC+3, no daylight saving).
EAT = timezone(timedelta(hours=3))

# What the customer's phone shows: "Pay <AccountReference>". Guides say max 12 characters.
ACCOUNT_REFERENCE_MAX = 12  # VERIFY AGAINST OFFICIAL DOCS: Daraja M-Pesa Express
TRANSACTION_DESC_MAX = 13  # VERIFY AGAINST OFFICIAL DOCS: Daraja M-Pesa Express


@dataclass(frozen=True)
class DarajaAccount:
    """Decrypted credentials for one shop (never logged, never returned by the API)."""

    environment: str
    account_type: str  # 'paybill' | 'till'
    shortcode: str
    party_b: str
    consumer_key: str
    consumer_secret: str
    passkey: str

    @property
    def transaction_type(self) -> str:
        # VERIFY AGAINST OFFICIAL DOCS: Daraja M-Pesa Express (TransactionType values)
        return (
            "CustomerPayBillOnline" if self.account_type == "paybill" else "CustomerBuyGoodsOnline"
        )


@dataclass(frozen=True)
class StkAccepted:
    merchant_request_id: str
    checkout_request_id: str
    customer_message: str


@dataclass(frozen=True)
class StkResult:
    """Final outcome from a status query; result_code None = not finished yet."""

    result_code: int | None
    result_desc: str


class DarajaError(Exception):
    """Safaricom refused or could not be reached. `message` is safe to show the cashier."""

    def __init__(self, message: str, status: int | None = None):
        super().__init__(message)
        self.message = message
        self.status = status


class DarajaClient:
    def __init__(self, http: httpx.Client | None = None, clock=time.monotonic, now=None):
        self._http = http or httpx.Client(timeout=30)
        self._clock = clock
        self._now = now or (lambda: datetime.now(UTC))
        # consumer key -> (token, monotonic expiry). Tokens last ~1 hour.
        self._tokens: dict[str, tuple[str, float]] = {}

    # ------------------------------------------------------------------ auth

    def _token(self, acct: DarajaAccount) -> str:
        cached = self._tokens.get(acct.consumer_key)
        if cached and cached[1] > self._clock():
            return cached[0]
        basic = base64.b64encode(f"{acct.consumer_key}:{acct.consumer_secret}".encode()).decode()
        r = self._send(
            "GET",
            f"{BASE_URLS[acct.environment]}/oauth/v1/generate",
            params={"grant_type": "client_credentials"},
            headers={"Authorization": f"Basic {basic}"},
        )
        if r.status_code != 200:
            raise DarajaError("M-Pesa login failed. Check the shop's M-Pesa keys.", r.status_code)
        body = r.json()
        expires_in = int(body.get("expires_in", 3599))
        # Renew a minute early so a token never expires mid-request.
        self._tokens[acct.consumer_key] = (body["access_token"], self._clock() + expires_in - 60)
        return body["access_token"]

    def _password(self, acct: DarajaAccount) -> tuple[str, str]:
        timestamp = self._now().astimezone(EAT).strftime("%Y%m%d%H%M%S")
        raw = f"{acct.shortcode}{acct.passkey}{timestamp}".encode()
        return base64.b64encode(raw).decode(), timestamp

    # ------------------------------------------------------------------ calls

    def stk_push(
        self,
        acct: DarajaAccount,
        *,
        amount: int,
        phone: str,
        reference: str,
        description: str,
        callback_url: str,
    ) -> StkAccepted:
        """Asks Safaricom to show "Pay KES <amount>" on the customer's phone."""
        password, timestamp = self._password(acct)
        r = self._send(
            "POST",
            f"{BASE_URLS[acct.environment]}/mpesa/stkpush/v1/processrequest",
            json={
                "BusinessShortCode": acct.shortcode,
                "Password": password,
                "Timestamp": timestamp,
                "TransactionType": acct.transaction_type,
                "Amount": amount,
                "PartyA": phone,
                "PartyB": acct.party_b,
                "PhoneNumber": phone,
                "CallBackURL": callback_url,
                "AccountReference": reference[:ACCOUNT_REFERENCE_MAX],
                "TransactionDesc": description[:TRANSACTION_DESC_MAX],
            },
            headers={"Authorization": f"Bearer {self._token(acct)}"},
        )
        body = _json(r)
        if r.status_code == 200 and str(body.get("ResponseCode")) == "0":
            return StkAccepted(
                merchant_request_id=str(body.get("MerchantRequestID", "")),
                checkout_request_id=str(body["CheckoutRequestID"]),
                customer_message=str(body.get("CustomerMessage", "")),
            )
        raise DarajaError(_error_text(body, "M-Pesa did not accept the request."), r.status_code)

    def query(self, acct: DarajaAccount, checkout_request_id: str) -> StkResult:
        """Asks Safaricom how a request ended, for when the callback never arrives."""
        password, timestamp = self._password(acct)
        r = self._send(
            "POST",
            f"{BASE_URLS[acct.environment]}/mpesa/stkpushquery/v1/query",
            json={
                "BusinessShortCode": acct.shortcode,
                "Password": password,
                "Timestamp": timestamp,
                "CheckoutRequestID": checkout_request_id,
            },
            headers={"Authorization": f"Bearer {self._token(acct)}"},
        )
        body = _json(r)
        if r.status_code == 200 and "ResultCode" in body:
            return StkResult(int(body["ResultCode"]), str(body.get("ResultDesc", "")))
        # Still processing, or not known yet: not a final answer.
        return StkResult(None, _error_text(body, "No answer yet."))

    def _send(self, method: str, url: str, **kwargs) -> httpx.Response:
        try:
            return self._http.request(method, url, **kwargs)
        except httpx.HTTPError as e:
            raise DarajaError("Could not reach M-Pesa. Try again.") from e


def _json(r: httpx.Response) -> dict:
    try:
        body = r.json()
    except ValueError:
        return {}
    return body if isinstance(body, dict) else {}


def _error_text(body: dict, fallback: str) -> str:
    return str(body.get("errorMessage") or body.get("ResponseDescription") or fallback)


def normalise_phone(raw: str) -> str | None:
    """07XX/01XX/+2547XX/2547XX -> 2547XXXXXXXX (12 digits). None if it isn't a Kenyan mobile."""
    digits = "".join(ch for ch in raw if ch.isdigit())
    if len(digits) == 10 and digits[0] == "0":
        digits = "254" + digits[1:]
    elif len(digits) == 9 and digits[0] in "17":
        digits = "254" + digits
    if len(digits) == 12 and digits.startswith(("2547", "2541")):
        return digits
    return None
