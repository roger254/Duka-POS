# NCBA payments plan (STK push + paybill push notifications)

Source: NCBA's "NCBA Till STK Push & Dynamic QR Code API" (2024), "NCBA Paybill-Level Push
Notifications Service Guide" (2023), and their "STK and API Push Request Letter". Everything
below that is not in those documents is marked **ASK NCBA**.

## 1. What NCBA offers (from their documents)

**STK push** (base `https://c2bapis.ncbagroup.com`)
- Token: `GET /payments/api/v1/auth/token`, Basic auth. Returns `access_token`, `expires_in`
  18000 (5 h). 401 = "Invalid API credentials".
- Start: `POST /payments/api/v1/stk-push/initiate`, Bearer token, JSON
  `{TelephoneNo, Amount, PayBillNo, AccountNo, Network:"Safaricom", TransactionType:"CustomerPayBillOnline"}`
  (all strings). 200 with `{TransactionID, StatusCode, StatusDescription, ReferenceID}`;
  failure is also 200 with `StatusCode "1"` and null IDs.
- Query: `POST /payments/api/v1/stk-push/query` `{TransactionID}` → `{status: SUCCESS|FAILED, description}`.
- **No callback URL** in the STK request, and the query returns no M-Pesa receipt number.

**Paybill-level push notifications (IPN)**
- NCBA POSTs every payment on the paybill/till to our endpoint, JSON (we tick JSON on the letter).
- Body (NCBA Till via 880100): `TransType, TransID (M-Pesa ref), FTRef, TransTime (YYYYMMDDhhmmss),
  TransAmount ("2.0"/"10.00"), BusinessShortCode, BillRefNumber (our till code), Narrative, Mobile
  (number OR a SHA-256 hash of it), name, Username, Password, Hash`.
- `Hash = base64( hex( sha256(secretKey + TransType + TransID + TransTime + TransAmount +
  BusinessShortCode + BillRefNumber + Mobile + name + "1") ) )`.
- We reply `{"ResultCode":"0","ResultDesc":"..."}` (or `"1"` on failure); NCBA only logs it.

**Dynamic QR** (optional, later): `POST /payments/api/v1/qr/generate` `{till, amount?}` → base64 PNG.

## 2. Design

The till keeps calling the same Hub endpoints (`POST /v1/payments/stk`, `GET /v1/payments/stk/{id}`).
The Hub picks Daraja or NCBA per shop. Credentials never reach the app.

1. **Start**: Hub gets an NCBA token (cached until 5 min before expiry), calls initiate, stores
   `TransactionID` on the `stk_requests` row (`provider='ncba'`).
2. **Result**: the till polls as today. While pending, the Hub calls the NCBA query (not more than
   every ~5 s). SUCCESS → paid, FAILED → failed.
3. **Receipt number**: comes from the IPN. The Hub matches an IPN to a pending/paid NCBA request
   by shop + amount + phone (or phone hash) + time window (10 min). One match → attach the
   M-Pesa receipt. Zero or several → keep it as an unlinked payment.
4. **Received payments feed**: every IPN is stored (unique `TransID`, so NCBA retries are harmless)
   and synced to the shop's devices. The till gets a "M-Pesa received" list so a cashier can
   confirm customers who paid the till number directly (no STK), and link one to a sale.
5. **IPN security**: per-shop secret in the URL path (like the Daraja callback, masked in logs) +
   constant-time check of Username/Password + Hash check. Bad hash → `ResultCode "1"`, nothing
   stored except a log line. HTTPS only.

### Hub changes (migration v6, with upgrade test)
- `ncba_configs(shop_id PK, paybill_no, account_no, stk_username_enc, stk_secret_enc,
  ipn_username, ipn_password_hash, ipn_secret_enc, updated_at)`.
- `stk_requests`: add `provider` (`daraja`|`ncba`, default `daraja`) and `ncba_transaction_id`.
- `received_payments(id, shop_id, provider, trans_id UNIQUE, ft_ref, amount_cents, phone,
  phone_hash, payer_name, bill_ref, narrative, trans_time, stk_request_id NULL, received_at)`.
- Admin command `python -m app.admin ncba-ipn <shop>` (**built, PR 1**): generates the IPN URL,
  Username, Password and Secret Key (letters and digits, secret 40 chars) and prints them once
  for the letter. Running it again replaces them. The STK username/secret key get their own
  command in PR 2 (read from env vars, like `set-daraja`).
- As built, a notification whose Hash doesn't match is still stored but flagged `hash_ok = 0`
  (URL secret + Username + Password already prove it came from NCBA) until NCBA confirms the
  Hash field order for NCBA Till payloads. Wrong URL/Username/Password, no TransID or a bad
  amount → `ResultCode "1"`, nothing stored.

### App changes
- Nothing for STK (same endpoints).
- "M-Pesa received" list (till + owner phone), link-to-sale action, synced via the existing outbox.
- Later: show the dynamic QR on the customer-facing screen.

## 3. PR order
1. Hub: IPN receiver + `received_payments` + `set-ncba` admin command + docs. **Deploy this first**:
   it gives you the URL and credentials for the letter, and the bank set-up takes time.
2. Hub: NCBA STK client (token cache, initiate, query) + per-shop provider choice + IPN matching.
3. App: "M-Pesa received" list and link-to-sale.
4. (Optional) Dynamic QR.

## 4. What you fill in on the letter
- Services: tick both. Format: JSON.
- Customer name, account number, NCBA till number(s) / paybill: yours.
- Endpoint/URL, Username, Password, Secret Key (API Push Notification section): printed by
  `docker compose exec hub python -m app.admin ncba-ipn 1` on the server (after PR 1 is deployed).
- STK Username / Secret Key: your choice (letters and digits, secret ≤ 50 chars); the Hub gets
  them in PR 2. Keep them in your password
  manager, never in chat or git.

## 5. ASK NCBA (before PR 2)
1. Is there a test (UAT) environment and base URL? The document only lists production.
2. Token auth: is Basic `username:secret key` (the letter's two STK fields) the password? The
   document says username/password.
3. Token method: GET (STK section) or POST (QR section)?
4. For an NCBA Till under 880100: `PayBillNo = 880100` and `AccountNo = our till code`?
5. Exact `Amount` format (whole shillings?) and phone format (`2547…` only?).
6. Field order of the IPN Hash for NCBA Till payloads (FTRef/Narrative are not in the formula),
   and the conditions under which `Mobile` arrives hashed.
7. Retry policy for IPNs when our endpoint is down or replies `ResultCode "1"`.
8. Source IP ranges for IPNs (so we can allow-list them).

## 6. Risks / warnings
- **No sandbox listed**: testing may need real KES 1 payments. ASK NCBA first.
- **Domain**: the IPN URL is registered with the bank by letter. Changing it later (e.g. leaving
  DuckDNS for a paid domain) means another letter. Decide on the domain before sending.
- **Personal data**: payer names and phone numbers are stored. The privacy policy (`/privacy`)
  already mentions this; ODPC registration may apply (legal question).
- Credentials go to NCBA on paper and by email: send them only to the official NCBA address and
  rotate them (new letter) if that email is ever exposed.
