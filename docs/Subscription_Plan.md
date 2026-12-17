# Subscriptions plan (monthly / yearly)

Decided 2026-12-16. Prices and trial length are **settings**, set by the owner of Duka POS in the
admin dashboard before launch.

## Decisions
- **Hybrid billing.** The Android app from Google Play subscribes with **Google Play Billing**
  (Play's Payments policy requires it for in-app subscriptions, "business productivity software"
  included, and Kenya has no alternative-billing program; Play keeps 15% of subscriptions).
  The **website and the desktop app** take **M-Pesa** (later card) directly. The Hub is the single
  source of truth: whichever way a shop pays, every device of that shop is unlocked.
  The Play build never shows a price, link or button for paying outside Play.
  VERIFY AGAINST OFFICIAL DOCS: Google Play Payments policy (answer 9858738), Service fees (112622).
- **Expiry.** Reminders before the due date, then a **7-day grace** (setting), then **read-only**:
  no new sales; viewing, reports, export and backups always keep working.
- **Dashboard and public pages inside the Hub**: FastAPI server-rendered pages, HTMX, Tailwind.
  Admin login with password + authenticator app (TOTP), short sessions, audit log of admin actions.

## Owner journey
1. Install the Android app (Play) or the desktop app (website). Set up the shop as today.
2. **Create shop account** (shop name, owner phone, email): the Hub creates the shop and its API key
   itself (no more server command), and the **trial** starts.
3. Payment details for the shop's own customers (Daraja / NCBA) are entered in the app and stored
   encrypted on the Hub.
4. **Add a till computer**: the app shows the website download link and a 6-digit link code (the
   existing device invite). No activation key to type.
5. **Pay**: Android → Play subscription. Website / desktop → M-Pesa STK to the Duka POS paybill.
6. Each device holds a **signed licence** (Ed25519) from the Hub: plan, paid-until, grace-until,
   device limit. The app checks it **offline**, refreshes it whenever it reaches the Hub.

## Licence
- Token = `base64url(payload JSON) + "." + base64url(Ed25519 signature)`.
- Payload: `v, shop, status (trial|active|grace|expired), plan, paid_until, grace_until,
  max_devices, issued_at`.
- The Hub signs with `HUB_LICENCE_SIGNING_KEY` (server `.env` only). The app embeds the
  **public** key. `python -m app.admin new-licence-key` prints a new pair.
- Endpoints: `GET /v1/licence` (till, API key) and `GET /v1/device/licence` (linked device).

## Build order
1. **Hub: subscriptions + licences** (this PR): plans, billing settings, subscriptions, payment
   ledger, signed licences, admin CLI to view/extend. Existing shops get a trial on upgrade.
2. **Hub: self-service shop sign-up** + trial start. Built:
   - Open sign-up for testing: `POST /v1/signup`, on with `HUB_OPEN_SIGNUP=1`. The app uses it automatically.
   - Email-code sign-up for launch: `POST /v1/signup/start` emails a 6-digit code, then
     `POST /v1/signup/verify` creates the shop. On with `HUB_EMAIL_SIGNUP=1` and an email backend.
   - Limits: each code lasts 15 minutes and allows 5 wrong tries. At most 3 codes per email
     and 60 codes in total per hour. Only a hash of each code is stored.
   - App screen for email sign-up: next.
3. **App: licence check**, reminders/banners, grace, read-only mode, "Add a till computer".
4. **Admin dashboard v1** (HTMX + Tailwind; **4a built**: login + TOTP, overview, shops, shop page
   with extend/suspend/resume, audit. **4b next**: payments, logs, plans/prices/trial settings): overview, shops, subscriptions, payments, devices,
   logs; actions (extend, free month, suspend); plans/prices/trial settings; TOTP; audit log.
5. **M-Pesa subscription payments** (website billing page + desktop app), reminders.
   - **5a built**: Hub `GET /v1/billing/plans`, `POST /v1/billing/stk`, `GET /v1/billing/stk/{id}`
     and the callback `/v1/billing/callback/<HUB_BILLING_CALLBACK_SECRET>`. Money goes to Duka POS's
     own paybill or till (`HUB_BILLING_MPESA_*`, sandbox first), and paying in full extends the
     subscription once. The desktop app's Subscription screen pays with it.
   - **5b built**: the billing website `/pay`. The owner signs in with a code sent to the shop's
     owner email, then pays by M-Pesa. It needs an email backend (`HUB_EMAIL_BACKEND`) and the billing account.
   - **5c built**: reminder emails (7 days and 1 day before the end, when the grace period starts,
     and when the shop goes read-only), once per period, checked hourly by the Hub.
6. **Play Billing** on Android; Hub verifies purchases with the Google Play Developer API.
7. **Public website**: landing, pricing, downloads, privacy, terms.
   - **Built** (served by the Hub): `/`, `/pricing`, `/download`, `/terms`, plus the updated `/privacy`.
   - Still to do: get the terms reviewed by a Kenyan advocate, set the download links once the Play
     listing and a Windows installer are public, and move to a real domain.

## Needed from you before launch (cost / legal)
- Your own business paybill or till + Daraja production go-live (subscription income).
- A real domain (DuckDNS is not suitable for a paid product).
- Play merchant (payments) profile for subscriptions.
  VERIFY AGAINST OFFICIAL DOCS: Play Console supported merchant countries.
- Tax on subscription income, eTIMS invoices for your own sales, VAT above the threshold.
  VERIFY AGAINST OFFICIAL DOCS: KRA VAT on digital services, eTIMS.
- Terms of service and refund policy; ODPC registration (you hold many shops' data).
- Card payments: a provider (e.g. Pesapal, Flutterwave, Paystack); fees to check.
- Email sending for sign-up codes: an SMTP provider (`HUB_EMAIL_BACKEND=smtp` + `HUB_SMTP_*`).
  Free tiers have daily limits. VERIFY AGAINST OFFICIAL DOCS: the chosen provider's SMTP
  settings and sending limits. Owner emails are personal data, so mention them in the privacy policy.
