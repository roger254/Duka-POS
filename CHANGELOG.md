# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions: [SemVer](https://semver.org/).

## [Unreleased] - New look: light/dark and sidebar

### Changed
- Version 0.2.3+10 (Play build).
- CI now skips a stack the change cannot affect: a `hub/`-only change does not start the Flutter
  job and a `lib/`/`test/`-only change does not start the Hub job. A `docs/`-only change starts
  neither. `workflow_call` (release, test-build, deploy-hub) still runs both, and a push with no
  usable base diff also runs both, so a release is never narrowed by mistake.

### Added
- **Diagnostics**: failures the app used to hide (a background sync that failed, an automatic
  backup that never ran, a refused push registration, an uncaught error) are now written to a local
  `app_log` table (schema v13) and shown on a Diagnostics screen the owner opens from Shop settings.
  The list can be cleared and shared as text. It never leaves the device on its own and is never
  synced to the Hub.
- Owner website: each shop shows how many offline sales wait to be checked, with a page to accept them one by one or all at once.
- Sync card: says how many new products or sales the Hub refused (trial product limit, or made after the subscription ended); they are sent again each sync until the Hub takes them.
- **Consolidating offline sales** (docs/Hub_Required_Plan.md, phase C):
  - When a till comes back online, the Hub lists any sale that arrived more than 10 minutes after
    it was made. Those sales count in reports and stock straight away.
  - The owner's phone shows "N offline sales to check" on home, opening a list with receipt, total,
    till, cashier, and when the sale was made and synced. The owner accepts them one by one or all.
  - Hub: `GET /v1/offline-sales` and `POST /v1/offline-sales/accept` (shop key), migration v15.
- **The app needs a Duka POS account** (docs/Hub_Required_Plan.md, phase B):
  - A new shop on a phone confirms the owner's email between the shop and owner steps. This creates
    the Hub shop and its free trial.
  - The Windows till can't start a shop. Its first screen only joins one with a code from the
    owner's phone.
  - Without a licence, Sell is locked. A shop with no Hub shows the owner "Connect with email"; a
    connected device that hasn't fetched its licence shows "Try again".
  - Trial shops stop at 100 active products (from the licence). Switching products off frees room.
  - Automatic open sign-up (`DUKA_AUTO_HUB_SIGNUP`) is now off by default.
- **Subscription limits enforced by the Hub** (docs/Hub_Required_Plan.md, phase A):
  - Trial shops can sync up to 100 active products (dashboard setting). Linking a device past the
    trial or plan limit is refused (the trial allows 3: the owner's phone plus 2 tills).
  - Sales made after a shop went read-only are refused at sync, along with their lines and payments.
    M-Pesa prompts stop too. Offline sales made while the shop could still sell get through.
  - Refused records are listed in the sync reply and counted on the dashboard's shop page.
  - The dashboard can set a shop's plan (or trial) and paid-until date. Each change goes into the
    payment history.
  - The licence now carries `max_products`.
- **Public website (Hub)**:
  - New pages: home `/`, pricing `/pricing` (prices from the dashboard; plans without a price say
    "coming soon"), download `/download` (links from `HUB_SITE_PLAY_URL` / `HUB_SITE_WINDOWS_URL`)
    and terms `/terms`.
  - The privacy policy now covers owner emails, subscription payments, Brevo and encrypted
    Backblaze backups.
  - The pages use no JavaScript and have strict security headers. The app never links to them.
- **Subscription reminder emails (Hub)**:
  - The Hub emails the shop owner 7 days and 1 day before the trial or subscription ends, when it
    ends, and when the shop becomes read-only. Each email is sent once per period.
  - The email links to the billing website when M-Pesa is set up; otherwise it points to the app.
  - It checks every hour (`HUB_REMINDER_INTERVAL_MINUTES`, 0 = off) and needs an email backend.
- **Billing website (Hub, `/pay`)**:
  - The owner signs in with a 6-digit code sent to the shop's owner email. Every address gets the
    same answer, so the page doesn't reveal who uses Duka POS.
  - They see each of their shops' status, pick a plan and get an M-Pesa prompt. The page updates by
    itself when the payment lands.
  - Sessions last 30 minutes idle and 2 hours at most. There is a CSRF check on every form, and the
    page has the same strict security headers as the dashboard. The Play build never links here.
- **Pay the subscription by M-Pesa (Hub)**: `GET /v1/billing/plans`, `POST /v1/billing/stk` and
  `GET /v1/billing/stk/{id}` (shop API key) send an STK prompt for the plan's price to **Duka POS's
  own** paybill or till (`HUB_BILLING_MPESA_*`). When Safaricom confirms the full amount, the
  subscription is extended once (also when only the status check settles it). Short payments
  and forged callbacks change nothing. Off until the account is set. Never used by the Play build.
- **Subscription screen (app)**: Shop settings → Subscription (owner) shows the trial or paid-until
  date. On the desktop app it also lists the plans and prices and sends an M-Pesa prompt, then
  waits for the payment and refreshes the licence. The Play build only shows the status: no prices,
  links or pay button (`DUKA_DIRECT_BILLING=on|off` overrides the per-platform default).
- **Off-server Hub backups**: `hub/deploy/backup.sh` also sends each nightly copy to Backblaze
  B2 through rclone's encrypted remote, so it's encrypted on the server before it leaves, and keeps
  30 days there. The log warns while that isn't set up. Setup and restore steps are in
  docs/Hosting_Oracle.md, step 9b.
- **Subscription licence in the app**: the till fetches the shop's signed licence from the Hub
  and checks the Ed25519 signature offline. Home shows the trial days left, "ends in N days" in
  the last week, and the days left in the 7-day grace. After the grace (or when suspended) the
  till is read-only: selling stops; products, stock, reports and backups still work. Turning the
  clock back can't add days. No licence (checks off, no Hub, or the Hub has no signing key)
  never blocks selling. The live Hub's public key is built in; override it with
  `--dart-define=DUKA_LICENCE_PUBLIC_KEY` (empty turns the checks off).
- **Profit per row in custom reports**: grouped by product, category or day, each row shows its
  gross profit (sales excluding VAT minus the cost copied at sale time) where cost prices are known,
  and the CSV copy has a Profit column. Cashier and payment rows have no profit figure.
- **Delete all data (temporary, testing only)**: an owner-only button in Shop settings that wipes
  this device (database, Hub connection, device link, shift pass) and returns to the setup wizard,
  so testers don't need to uninstall. Backups are kept. Turn off with
  `--dart-define=DUKA_TEST_TOOLS=false`; remove before launch.
- **Close, reopen or delete a shop (dashboard)**:
  - *Close* stops the shop's API key and unlinks its devices. Its records stay, and it can be reopened.
  - *Delete* removes a test or duplicate shop and everything it synced, after you type its name.
    It's refused for shops with payment records, which are kept for the accounts.
  - Closed shops are marked in the Shops list. Every action goes in the audit log.
- **Live dashboard (Hub)**: the Logs page refreshes itself every 10 seconds and the Shops list
  every 30 seconds. Automatic refreshes don't keep a session alive, so the 30-minute idle logout
  still applies. Logs now also show failed requests (HTTP 400 and up) and sign-up events: code
  sent, wrong code, new shop, and refused because a setting is off. Emails show as
  `a***@domain`.
- **Email-code sign-up (Hub)**: `POST /v1/signup/start` emails the owner a 6-digit code, and
  `POST /v1/signup/verify` creates the shop, its key and its trial, and marks the email as
  verified. Codes last 15 minutes and allow 5 wrong tries. At most 3 codes per email and 60 in
  total per hour. Only a hash of each code is kept. On with `HUB_EMAIL_SIGNUP=1` plus
  `HUB_EMAIL_BACKEND=smtp` (`HUB_SMTP_*`) or `log` (test Hubs). Hub migration v10.
- **Connect with email (app)**: in Shop settings, an owner whose shop has no Hub key taps
  *Connect with email*, enters their email and the 6-digit code it receives. The Hub creates the
  shop's account, key and trial, and the key is saved by itself. English and Swahili.
- **Automatic Hub set-up (testing)**: once the owner is logged in, a new shop signs itself up
  on the default Hub (`https://dukapos-hub.duckdns.org`, change with
  `--dart-define=DUKA_HUB_URL=...`) and saves its API key; if offline it tries again at the next
  owner login. Joined staff devices and shops that already have Hub settings are left alone.
  Shop settings shows the default Hub address. Turn off with `--dart-define=DUKA_AUTO_HUB_SIGNUP=false`.
- **App sign-up on the Hub (testing)**: `POST /v1/signup` creates a shop, its API key and
  its free trial in one step. Off unless `HUB_OPEN_SIGNUP=1`; at most 30 per hour. Shops now
  keep the owner's name, email and phone, and the dashboard shows whether a shop signed up in
  the app or was made by the admin (Hub migration v9).
- **Admin dashboard v1 (Hub, `/admin`)**: login with email + password + authenticator code
  (TOTP, each code once, 5 wrong tries lock the email for 15 min), 30-minute idle sessions,
  CSRF checks and strict security headers. Pages: Overview (active / trial / grace / expired,
  income this month, due in 7 days, latest payments, newest shops), Shops (live search and status
  filter), Shop (subscription, devices, payments, admin actions; Extend, Suspend, Resume).
  Every login and change goes to an audit log. `python -m app.admin create-admin <email>`.
  Server-rendered (Jinja2 3.1.6, python-multipart 0.0.34) with htmx 2.0.11 and Tailwind 4.3.5,
  built in `hub/admin_ui` and committed to `hub/app/static`. Hub database v8.
- **Subscriptions on the Hub (step 1 of `docs/Subscription_Plan.md`)**: plans (monthly/yearly,
  prices set later), billing settings (trial 30 days, grace 7 days, trial device limit), each shop's
  subscription (trial / active / grace / expired / suspended) and an append-only payment ledger
  where a repeated payment notice never extends twice. `GET /v1/licence` (till) and
  `GET /v1/device/licence` (linked device) return the status signed with Ed25519 so the app can
  check it offline. Admin: `new-licence-key`, `subscription`, `extend --days`, `suspend`, `resume`.
  Hub database v7; existing shops start a 30-day trial.
- **NCBA payment notifications (Hub)**: NCBA can push every payment on a shop's till/paybill to
  `/v1/payments/ncba/<secret>`. The Hub checks the URL secret, Username, Password and NCBA's Hash,
  stores each payment once (amount in cents) in `received_payments`, and answers `ResultCode` "0"
  or "1". `python -m app.admin ncba-ipn <shop>` prints the URL and credentials for NCBA's letter.
  Hub database v6 (`ncba_configs`, `received_payments`).
- **Privacy policy page**: the Hub serves a public privacy policy at `/privacy` (for Google Play).
  The contact email comes from `PRIVACY_CONTACT_EMAIL` in the Hub's `.env`.
- **NCBA plan** (`docs/NCBA_Plan.md`): STK push + paybill push notifications, from NCBA's documents.
- **Google Play release signing**: Android release builds are signed with the upload key named in
  `android/key.properties` (git-ignored, written by hand on the build PC). Without that file they fall
  back to the debug key with a Gradle warning. Steps are in `docs/Secrets.md`.
- **Push notifications for shift requests (Android)**: when a staff phone asks to start a
  shift, the owner's and managers' Android phones get a "Shift request" notification, and an open
  Phone shifts card shows it at once. A phone registers for this when the owner or a manager logs
  in on it; locking keeps it; a cashier logging in removes it. The Hub sends through Firebase Cloud
  Messaging (HTTP v1) when `FCM_PROJECT_ID` and `FCM_SERVICE_ACCOUNT_FILE` are set, and only logs
  otherwise. Dead tokens are dropped. New app packages: `firebase_core` 5.3.0, `firebase_messaging`
  17.2.0, plus the Google services Gradle plugin 4.6.0. `google-services.json` and the Hub's
  service-account key are kept out of git; builds without them simply have no push. iPhone needs a
  paid Apple account (later); the Windows till has no Firebase push and keeps its 15 s check.
- **Approve phone shifts on your own phone** (Hub schema v5, no app schema change): the owner or a
  manager logged in on their own linked phone sees the same *Phone shifts* card and decides there.
  Each decision asks for their PIN, which the Hub checks against the synced PIN hash; 5 wrong PINs
  per phone or per person block it for 15 minutes. New Hub endpoints:
  `GET /v1/device/shift-requests`, `POST /v1/device/shift-requests/{id}/decide` (device token + PIN).
  The Hub now needs `bcrypt` (5.1.0).
- **Hub: push tokens, ready for Firebase** (Hub schema v5): `PUT`/`DELETE /v1/device/me/push-token`
  stores one token per device for the person logged in. When a phone asks to start a shift, the
  Hub picks the approvers' tokens and hands them to a push sender. Until a Firebase project is set
  up the sender only writes a log line, so nothing is sent yet and the app does not register tokens.
- **Approve phone shifts on the main till** (no schema change): a *Phone shifts* card on the
  Dashboard (only while someone is waiting or a phone shift is running) and in Shop settings lists
  phone shift requests with **Approve** / **Decline**, and running shifts with **End shift**. It
  refreshes every 15 s, and shows only for the owner or staff who can manage staff, once the Hub
  is set up. The decision is recorded on the Hub under the person logged in.
- **Phones: sell only during an approved shift** (no schema change): on a phone that joined the
  shop, a cashier opening Sell sees **Ask to start a shift**. The phone then waits (checking every
  few seconds) until the owner or a manager approves it on the main till, and sells until closing
  time. It locks again at closing time (even offline), when the shift is ended from the main till,
  or if the phone's clock is set back. The owner and managers can sell on a phone without asking.
- **Opening hours** (database schema v12): Shop settings › *Opening hours* takes the time the
  shop opens and closes (24-hour Kenya time, e.g. 08:00 and 19:00). They sync to the Hub and to
  linked devices; shifts approved for phones will end at closing time.
- **Hub: phone shift requests** (Hub schema v4; nothing on screen yet): a phone can ask to start a
  shift for the person logged in on it, and the main till can approve, decline or revoke it. A
  shift ends at the shop's closing time (or midnight). Only the main till can decide, and only for
  the owner or a manager. New endpoints: `POST /v1/shifts`, `GET /v1/shifts/{id}`,
  `GET /v1/shift-requests`, `POST /v1/shift-requests/{id}/decide`.
- **Receipt numbers per device and a below-zero stock flag** (no schema change):
  - Once a till or phone syncs with the Hub, its sales are numbered with its own prefix, e.g.
    `TILL1-0042` or `PH1-0007`, so two devices never print the same number. Sales lists, the
    sale screen and the receipt show it. Tills that don't sync keep `Sale #42`.
  - Products with stock below zero (more sold than recorded, e.g. two devices sold the last one
    before syncing) show **Below zero** on Stock levels, with a filter and a "count it and adjust"
    note on the product, and come first in the Dashboard's low-stock card and the home count.
- **Phones fill up from the Hub** (no schema change): a phone that joins with a code now copies
  the shop's details, VAT rates, staff (with their PINs and permissions), products, sales, stock
  movements and shift logs from the Hub, then shows the login screen. Linked devices sync by
  themselves every 2 minutes (receive first, then send); the waiting screen has **Sync now**.
  - Sales only move forward (awaiting payment -> paid -> cancelled); stock movements, sale lines
    and payments are never changed once there.
  - For products, VAT rates, people and shop details the Hub's copy wins, except when this
    device changed the same thing and hasn't sent it yet; then its change goes up and wins.
  - A joined phone takes the shop's VAT rates instead of sending its own default set.
  - If something arrives before what it belongs to (e.g. a payment before its sale), syncing
    stops there and tries again next time; the error shows on the Sync card.
  - Unlinking a device switches its syncing off.
- **Sync this till to the Hub** (no schema change): Shop settings › *Sync with the Hub* (shown once the
  Hub is set up). **Turn on sync** registers the till with the Hub, then sends every existing record
  once; after that only changes go. **Sync now** sends what is waiting; the card shows how many
  changes wait, the last sync time and the last error. A failed send loses nothing: it is retried
  next time. Product photos, the shop logo and login picture stay on the till. Receiving other
  devices' changes comes next.
- **Getting ready to sync** (database schema v11; nothing to see on screen yet):
  - Every product, sale, sale line, payment, stock movement, person, VAT rate and shift log gets a
    unique ID that will be the same on every linked device. Existing data gets its IDs during the
    upgrade.
  - Sales can hold a receipt number with the device's prefix (e.g. `PH1-0042`); used once syncing starts.
  - Once a device is linked and syncing is switched on, the database itself notes every change that
    still has to go to the Hub (`sync_outbox`). Unlinked tills note nothing.
  - Hub: `POST /v1/devices/self`, `POST /v1/sync/push`, `GET /v1/sync/pull` (Hub schema v3).
- **Link devices to a shop** (no app schema change; Hub schema v2):
  - **Staff → person → Link a device** makes a one-time 6-digit code and QR code on the Hub for a phone or
    till, valid for 15 minutes, with a countdown and *New code* when it expires. Needs the Hub set up.
  - **Join an existing shop** on the first-run screen: scan the QR (Android, iPhone, Mac) or type the Hub
    address and code. The device token is kept in the OS secure store.
  - A joined device shows *Linked to <shop>* until Hub sync (next phase) copies the shop's products and
    staff to it. *Unlink this device* undoes it.
  - **Shop settings → Linked devices** lists joined tills and phones with their receipt prefix and last seen
    time; *Revoke* stops one working with the Hub straight away.
  - Hub: wrong codes are limited (10 per address, 200 overall per 15 minutes); codes work once.
- **Shift logs** (database schema v10: `shift_logs` table):
  - Every staff login and lock/logout is recorded locally with the date and time.
  - **Staff → Shift logs** (clock icon) shows who logged in and out for Today, Yesterday or the Last 7 days,
    with a staff filter.
- **Dashboard, tour and custom reports** (database schema v9: `shop_settings.brand_background`, `show_intro`,
  `dashboard_layout`):
  - **Dashboard** for owners and managers (their new start page): welcome banner, today's figures (takings,
    sales, average, profit), shortcuts to every allowed screen, and cards for the takings chart, latest sales,
    low stock, best sellers, stock in and out, and payment methods.
  - **Customise the dashboard** (Dashboard → Customise, or Shop settings → Dashboard): switch cards on or off
    and drag them into any order. Saved for the whole shop.
  - **Custom report** (Reports → Custom report): any date range (or today / this week / this month / last 30
    days), grouped by product, category, cashier, payment method or day. *Copy as CSV* to paste into a spreadsheet.
  - **Welcome tour** before the login screen when the app starts: six features slide past with small
    animations; *Get started* or *Skip* goes to login. Can be switched off in Shop settings → Login screen.
  - **Login picture**: Shop settings → Login screen → *Choose picture* puts a photo behind the welcome panel
    (and the tour), tinted in the shop colour so the text stays readable. Shrunk to 1280 px before saving.
  - Dark mode uses soft slate-navy layers instead of near-black, with cards clearly lighter than the page.
- **Admin look** (no schema change):
  - Light grey-blue background, white cards with thin borders, a flat white sidebar with uppercase section
    labels and an accent bar on the selected item. One header bar per screen: bold title on the left; Hub dot,
    the person's name, role and initials (opens the account menu) and Lock on the right.
  - Dashboard: a welcome banner ("Good morning, Amina" + shortcuts to Sell, Receive stock and Products),
    Day / Week / Month tabs, stat cards with a coloured icon and an up/down arrow, dots and a dotted grid on
    the takings chart, and three tables: latest sales (with Paid / Cancelled / Awaiting chips), best sellers
    and the latest stock in and out.
  - Sales and Reports: tap the date to pick any past day from a calendar.
  - Products and Stock levels: summary pills that filter (all, low stock, out of stock), a sort menu
    (name, price, stock) and, on wide screens, a table with product, category, VAT, stock bar and price.
  - Staff: person cards with the role colour, an active dot and icons for what each person may do; the
    editor offers role cards (Cashier, Storekeeper, Manager) with a short description.
  - Shop settings: **VAT rates** — add a rate, rename it, change it, or switch it off (the default 16% rate
    always stays on). Past sales keep the rate they were sold at.
  - Phones: cashiers (people who sell but don't see reports) start on Sell; Back leads to the home tiles.
- Database schema v6: `users.theme_choice`. Each person picks **Light** or **Dark** (dark until they choose);
  the new look spreads out in a circle from where they tapped.
- Wide screens (840 px or wider) use a labelled **sidebar** (Menu / Account) that can shrink to icons only;
  screens open beside it with a short fade. Owners and managers start on Reports.
- Light theme, rounded cards and fade-in page transitions, all tinted with the shop's colour.
- **Reports dashboard**: summary cards with % change against the period before and a takings sparkline,
  an animated takings-over-time chart with a hover tooltip, a busy-hours grid (weekday × hour), bars for
  payment methods and cashiers, and a "Running low" list. Cards slide in one by one; loading shows placeholders.
  Charts use `fl_chart` 1.3.2.
- **Look and feel pack:**
  - Sell: a *Best sellers* row (the top 12 of the last 30 days, one tap adds the item); basket lines
    slide in and out, and the line total "bumps" when the same item is scanned again; category chips list a
    category's products. Till keys: F2 search, F8 Cash, F9 M-Pesa, Esc clear (shown in button tooltips).
  - Cash: big quick-amount buttons (exact and the next round notes) and an on-screen number pad on
    tablets and till PCs (the keys never take focus, so the scanner still works).
  - Sale complete: a full card with an animated tick and the change in very large numbers.
  - Product photos (optional, shrunk to 320 px before saving) and categories (optional, each with its own
    colour). Photos and categories show on Products, Stock levels, Stock in and Sell, with category filters.
  - Home: a *Today* strip (sales total and low-stock count, each opens its screen; cashiers see their own
    sales only) and a Hub status dot (green = connected, grey = offline, amber = checking; hidden when no Hub
    is set up; checks every 2 minutes).
  - Stock levels: a stock health bar per item (red at or below the warn level, amber up to twice it, green).
  - Loading placeholders instead of spinners; the sidebar's selected pill slides between entries; tiles lift
    under the mouse.
  - Branding: the shop logo appears large and faint on the login and setup panels; shared receipts show
    the shop name and a top band in the shop colour. Four more theme colours (Forest green, Navy, Magenta,
    Coffee brown).
  - High contrast: a per-person switch in the account menu (also follows the device's own high-contrast
    setting).
- Database schema v8: `products.category`, `users.high_contrast`, new table `product_photos`.
- **Screens polished to the new look:** Products, Stock levels and stock history, Sales and sale details,
  Staff, Stock in and Shop settings now use rounded panel lists, initials badges, status chips and friendly
  empty states. Shop settings is grouped into cards (Shop and look, Receipt details, Hub). On wide screens
  Sell shows the basket on the left and a checkout panel (big total, Cash and M-Pesa buttons) on the right.
- **Backups and restore** (Phase 6, owner / "Back up and restore data"): a backup is saved automatically on
  the first login of each day (last 14 kept), plus *Back up now*. Each backup can be saved elsewhere (USB) or
  shared (Drive, email). Restoring checks the file first (healthy, a Duka POS shop, not from a newer app
  version), shows what is in it, saves a safety copy of the current data, then swaps the database and asks
  everyone to log in again. A new device can restore straight from the first setup screen. Backups are
  made with SQLite `VACUUM INTO`, so they are consistent while the app runs. The Hub key is not included.
- Database schema v7: `sale_lines.unit_cost_cents`. Each sale line keeps the product's cost price at the
  moment of sale. Older lines keep no cost and are left out of profit (not guessed from today's cost).
- **Gross profit** card on Reports: sales excluding VAT minus cost, with the margin. If some items sold had no
  cost price it says how many were covered. Before rent, wages and other expenses.
- **Refunds per cashier**: cancelled sales are counted against the cashier who made them.
- New **login and first-time setup** look: a panel in the shop's colour (logo, name, date) next to the form on
  wide screens, on top on phones; steps slide in. During setup the panel previews the chosen colour, logo and name.
- **Demo data** (debug/test builds only): Shop settings → *Load demo data* adds demo products, two demo
  cashiers and ~6 weeks of sales through the normal sale code. It cannot be removed, so only use it on a test till.

### Fixed
- **Login on a shop with only the owner**: after locking, typing the owner PIN did nothing (the
  pad just cleared), because the login used the "picked" person, and with one account nobody is
  picked. Found on the first Google Play test build. Version 0.2.1+3.
- Hub: its own log lines (e.g. `push: Firebase Cloud Messaging on`, `push: off`) now show in
  `docker compose logs`; before, only errors did, so a working push setup looked silent.
  `docs/Hosting_Oracle.md` gained the Firebase key steps (owner uid 10001), who runs what
  (`deploy` vs `ubuntu`), and what to do about "out of capacity".
- Receipts could not be viewed on a till with nowhere to share to (e.g. Windows): a **View receipt** button
  now shows the receipt on screen, after a sale and on the sale details screen.
- Product editor tax/unit boxes no longer overflow on narrow windows.

## [Unreleased] - Phase 2a: checkout and cash sales

### Added
- Database schema v3: `sales`, `sale_lines`, `payments`. Sale lines and payments are append-only (triggers refuse
  UPDATE/DELETE); a mistake is fixed by cancelling the sale. Existing v1/v2 databases upgrade automatically.
- **Sell** screen: scan or search to add items (scanning the same item again adds 1), tap a line to change the
  quantity, red warning when selling more than the stock count shows (allowed), running total with VAT included.
- **Cash payment**: amount received with quick buttons (exact, next round notes), change shown, sale saved in one
  transaction (sale + lines + payment + stock deduction). Name, price and tax are copied onto the sale so receipts
  never change. A barcode scanned into the cash box is refused.
- **Sales** screen: sales per day (cancelled sales shown but not counted), sale details with payment and change.
- **Cancel sale** with a required reason: new permission "Cancel sales and refund" (in the Manager preset); goods
  go back into stock as new ledger lines.

- **Receipts** (Phase 2c): after each sale, and from any sale's details, share the receipt as a **picture**
  (for WhatsApp) or a **PDF** through the system share sheet. Laid out as an 80 mm till slip with logo, shop
  details, items with tax class, total, VAT per tax class, cash and change, and a footer message.
  Uses pdf 3.13.1, printing 5.15.1 (PDF to picture) and share_plus 13.3.1.
- Sale-complete dialog shows the change in large numbers, with the receipt buttons and **New sale**.
- Database schema v4: shop phone, location, KRA PIN and receipt message (Shop settings), with upgrade test.
- **M-Pesa STK Push (Phase 2b)**:
  - Hub backend (`hub/`): SQLite schema with Fernet-encrypted per-shop Daraja Paybill/Till credentials,
    per-shop `X-Api-Key` auth, STK Push + STK Query fallback, secret callback URL masked in access logs,
    admin CLI (`create-shop`, `set-daraja`, `rotate-callback-secret`), and local dev runner (`app.local`).
  - Client app: Hub address & Shop API key stored in OS secure storage (`flutter_secure_storage`) under
    **Shop settings** with **Test connection**; **M-Pesa** button on **Sell** screen (phone prompt, STK push,
    polling, retry on cancel/fail, M-Pesa receipt code on receipt & sale details, and **Check M-Pesa status**
    for pending sales).
  - Database schema v5: `sales.mpesa_request_id` with upgrade test.
- **Reports (Phase 4a)**: new **Reports** screen (permission "View reports and metrics") for a day, week
  (Monday–Sunday) or month: total sales, number of sales, average sale, VAT included, sales excluding VAT,
  cancelled and awaiting-M-Pesa counts, takings by payment method, by cashier, and the top 10 best sellers.
  Totals are summed by SQLite and refresh live. No schema change.

### Known gaps
- M-Pesa is tested against the Daraja sandbox; live production go-live still needs official Daraja docs
  verification (`VERIFY AGAINST OFFICIAL DOCS` notes in `hub/app/daraja.py` and `hub/app/payments.py`).
- No receipt printer support yet (waiting for printer models).
- Receipts are not KRA eTIMS invoices yet (Phase 3).
- Emoji and scripts outside Latin/Greek/Cyrillic print as "?" on receipts.
- ~~Reports show takings, not profit~~ fixed later: schema v7 records the buying price on each sale line
  and Reports has a gross profit card (sales made before v7 count as "no cost recorded").
- NCBA bank paybill (880100) STK push: waiting for NCBA API access; only Safaricom Daraja is supported.

### Fixed
- "Helvetica has no Unicode support" warnings on every receipt: receipts now use the bundled Noto Sans font
  (SIL Open Font License 1.1, `assets/fonts/OFL.txt`), so accented letters, Greek and Cyrillic print correctly.
- A barcode scanned while the sale-complete dialog is open closes it; scan that item again.

### Changed
- Cashiers see only their own sales. New permission "See every cashier's sales" (in the Manager preset);
  cancelling another cashier's sale also needs it. Enforced in `SalesService`, not only on screen.

## [0.2.0] - 2026-12-14 - Phase 1 (tester build `test-v0.2.0-b1`)

### Added
- `Money` (integer cents) and `Quantity` (thousandths) types with exact parsing/formatting.
- Drift database v1: tax classes (default B = VAT 16 %), products, barcodes, append-only stock ledger
  (UPDATE/DELETE refused by triggers), users, per-user permissions, shop settings.
- Shop setup wizard: shop name, theme colour (8 choices), optional logo, owner name + PIN.
- Staff login with PIN keypad (touch and physical keyboard); bcrypt PIN hashes; lockout after 5 wrong PINs
  (30 s, doubling to 5 min).
- Home screen showing only permitted features; lock button; change own PIN.
- Staff screen: add staff, role presets (Cashier, Storekeeper, Manager), per-permission ticks, reset PIN,
  deactivate/reactivate. Shop settings screen.
- `docs/User_Guide.md` for onboarding shop staff.
- Products: list/search (name, SKU, barcode), editor with tax class (default B), unit, VAT-included hint,
  buying price, low-stock level, multiple barcodes, deactivate.
- Receive stock: scan or search, create a product from an unknown barcode, delivery note reference.
- Stock levels with low-stock filter, per-product movement history, adjustments with a required reason.
- Barcode scanning: USB keyboard-wedge scanners (e.g. Metrologic MS9540) everywhere a search box is shown;
  camera scanning on Android/iOS/macOS via mobile_scanner 7.5.1 (not available on Windows).
- Scanner safety: scans into the PIN pad are ignored (no lockout); scans into a quantity box switch product;
  one stock movement is capped at 100,000 units.

- All screens in English and Kiswahili (draft); each person picks a language in the account menu,
  remembered per user (`users.language_code`). Test guards that both translation files stay in sync.

### Fixed
- Changing language crashed (`no such column: language_code`) on databases created before the language
  feature. Schema is now v2 with a migration that adds the column; existing shops and staff are kept.

### Removed
- Phase 0 Hello screen.

### Known gaps
- Error messages raised by checks (e.g. "Enter the product name.") are English only.
- Swahili text is a draft; needs review by a native speaker.
- Permission changes apply at the person's next login.
- USB scanner and camera scanning not yet tried on real hardware (deferred until the scanner arrives).

## [0.1.0-alpha] - Phase 0

### Added
- Repository layout, `.gitignore` covering secrets, Flutter, Android, iOS and Python.
- Hub stub (`hub/`): FastAPI app factory with public `GET /healthz`, pytest tests, ruff lint,
  Dockerfile (Python 3.12, non-root user), docker-compose with Caddy for HTTPS.
- CI/CD skeleton: `ci.yml` (Hub pytest + ruff, Flutter build_runner/analyze/test on Linux),
  `release.yml` (tag `v*.*.*`: Android/Windows/macOS builds with SHA-256 files, secret-gated
  steps skip themselves), `deploy-hub.yml` (manual SSH deploy with pinned host key + health check).
- Docs: `docs/Guide.md`, `docs/Secrets.md`, `docs/Accounts.md`, task tracker `Duka_POS_Task_List.xlsx`.

- Flutter app (Flutter 3.47.5 / Dart 3.13.4) for Windows, macOS 12, Android API 24, iOS 15:
  Riverpod 3.5, Drift 2.36, Dio 5.11, path_provider, English + draft Swahili translations,
  Hello screen showing the build version (`--dart-define=DUKA_VERSION`), 3 tests.
- Stricter analyzer settings; `.gitattributes` for consistent line endings.

### Changed
- CI pins Flutter 3.47.5 and uses the latest major versions of all GitHub Actions (Node 20 deprecation).
- Dropped `--delete-conflicting-outputs`: removed in build_runner 2.17.
- Release builds derive build-name `x.y.z` and display version from the tag.

### Known gaps
- iOS minimum is 15.0 (Flutter 3.47 floor), not 13 as planned.
- Android release builds are signed with the debug key until the upload keystore is wired in.
