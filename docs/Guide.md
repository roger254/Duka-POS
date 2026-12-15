# Duka POS: the guide (read top to bottom)

This explains every piece of code in the order you should read it. Each phase adds sections.
Comparisons to Java/Python are there to help you map Dart onto what you already know.

---

## Part 0: Foundation (Phase 0)

### 0.1 Repository layout

```
DukaPos/
├─ .github/workflows/   CI/CD (ci.yml, release.yml, deploy-hub.yml)
├─ docs/                this guide, Secrets.md, Accounts.md
├─ hub/                 Python server (FastAPI)
├─ lib/  test/ ...      Flutter app (pending: created with `flutter create`)
├─ CHANGELOG.md
└─ Duka_POS_Task_List.xlsx
```

One repo ("monorepo") holds both the app and the Hub, so one pull request can change an API on
both sides and CI tests them together.

### 0.2 `.gitignore`
Lists files git must never track. The top block is the most important: keystores, `.env`, `key.properties`,
service-account JSON. If one of these ever shows up in `git status`, stop and ask why.

### 0.3 The Hub stub (`hub/`)

Read in this order:

1. **`requirements.txt` / `requirements-dev.txt`**: like a Maven `pom.xml` dependency list.
   Runtime packages are separate from dev tools, so the Docker image stays small. Versions are pinned with `==`
   so every machine installs exactly the same thing.
2. **`app/config.py`**: reads settings from environment variables into a frozen `dataclass`
   (like an immutable Java record). Secrets will arrive this way and never sit in the code.
3. **`app/main.py`**: `create_app()` is an *app factory*. Production calls it with real settings;
   tests call it with fake settings. This is the same idea as constructor injection in Java.
   `@app.get("/healthz")` registers a route, much like `@GetMapping` in Spring.
   `/healthz` is public, so it returns only `status` and `version`.
4. **`tests/test_health.py`**: pytest finds functions named `test_*`. `TestClient` calls the app
   in-process, with no network, so the tests are fast and need no running server.
5. **`pyproject.toml`**: pytest config (where the tests are) and ruff lint rules. `S` = security checks
   (bandit rules), `B` = common bugs.
6. **`Dockerfile`**: builds the server image on Python 3.12 and runs as a non-root user. `/data` is a
   volume, so the SQLite DB survives container rebuilds.
7. **`docker-compose.yml` + `Caddyfile`**: two containers. Caddy faces the internet (ports 80/443) and
   gets HTTPS certificates automatically. The Hub is only reachable through Caddy.
8. **`.env.example`**: template for the real `.env` on the server. The real one is never committed.

Run locally:
```
cd hub
.venv\Scripts\python -m pytest -v
.venv\Scripts\python -m uvicorn app.main:app --reload
```
Then open http://127.0.0.1:8000/healthz.

### 0.4 CI/CD (`.github/workflows/`)

Branch flow: `feature/*` → `development` (untested, for testers) → `main` (tested; test app) → `release`
(customers). Everything goes through pull requests; see the table in README.md.

- **`ci.yml`**: runs on pushes to every branch except `main`/`release`, and on pull requests. Job `hub`: ruff then
  pytest on Python 3.12. Job `flutter`: `pub get` → `build_runner` → `analyze` → `test`, pinned to Flutter 3.47.5.
  `workflow_call` lets other workflows reuse it, so a build can never skip the tests.
- **`build.yml`**: a *reusable* workflow (like a shared function). Inputs choose the platforms (APK, AAB, Windows,
  macOS) and the version. Every file gets a `.sha256` next to it; in Phase 6 the app checks this hash before installing.
- **`test-build.yml`**: push to `main` → CI → Windows zip + Android APK → private pre-release
  `test-v<version>-b<run>`. The app shows `0.1.0-test.<run>` so testers can report exactly which build they used.
- **`release.yml`**: push to `release` → reads `version:` from pubspec.yaml → refuses if tag `v<version>` exists
  (you forgot to bump) → CI → all platforms → GitHub Release + tag. Store uploads come later (paid accounts).
  **Android builds are still signed with the debug key**; fine for testers, must change before any Play upload.
- **`deploy-hub.yml`**: manual. It SSHes to the VPS with a *pinned* host key (it refuses an
  impostor server), checks out the exact commit, rebuilds the containers, then polls `/healthz`.

How to diagnose a red CI run: open the run in the GitHub Actions tab, expand the first red step, and read
the last 20 lines. Reproduce the same command locally (they are the same commands as in this guide).

### 0.5 Flutter app

Created with `flutter create --org ke.dukapos --project-name duka_pos --platforms windows,macos,android,ios .`
on Flutter 3.47.5. The platform folders (`android/`, `ios/`, `macos/`, `windows/`) are mostly generated "runner"
projects that host the Dart code; you rarely edit them. The first commit on that branch is the *unmodified*
output, so `git diff` shows exactly what we changed afterwards.

Minimum OS versions (set by Flutter 3.47.5, see `*.pbxproj` and `build.gradle.kts`):
Android API 24 (written explicitly), **iOS 15.0** (Flutter's floor; the plan said 13), macOS 12.0, Windows 10.

Read in this order:

1. **`pubspec.yaml`**: Dart's `requirements.txt` / `pom.xml`. `^3.5.0` means "3.5.0 or newer, below 4.0.0".
   `pubspec.lock` (committed) records the exact versions, like a pip freeze. Packages:
   `flutter_riverpod` (state), `drift` + `drift_flutter` (SQLite), `dio` (HTTP), `path_provider`
   (OS folders such as application support), `intl` + `flutter_localizations` (languages).
   Dev only: `build_runner` + `drift_dev` (code generators), `flutter_lints`.
   `generate: true` makes `flutter pub get` also generate the translation classes.
2. **`analysis_options.yaml`**: settings for `flutter analyze`. `strict-casts`/`strict-inference`/`strict-raw-types`
   make Dart behave more like strict Java generics, so fewer `dynamic` surprises. Generated files are excluded.
3. **`l10n.yaml` + `lib/l10n/app_en.arb`, `app_sw.arb`**: translations as JSON. `app_en.arb` is the template;
   `{version}` is a typed placeholder. Generated `app_localizations*.dart` are git-ignored and rebuilt by `pub get`.
   The Swahili strings are a first draft; have a native speaker review them.
4. **`lib/main.dart`**: `main()` calls `runApp(ProviderScope(child: DukaPosApp()))`. `ProviderScope` is
   Riverpod's container (think: a small dependency-injection container) and must wrap the whole app once.
5. **`lib/src/app_info.dart`**: `String.fromEnvironment('DUKA_VERSION')` is a *compile-time* constant filled by
   `--dart-define`. `appVersionProvider` is a plain `Provider`, the simplest Riverpod type: a value others can read,
   and tests can replace with `overrideWithValue`.
6. **`lib/src/app.dart`**: `DukaPosApp` builds `MaterialApp` (theme, translations, first screen). `const` constructors
   let Flutter skip rebuilding unchanged widgets. The optional `locale` lets tests force a language.
7. **`lib/src/hello_screen.dart`** *(removed in Phase 1; replaced by the setup/login/home screens)*: a `ConsumerWidget`, a widget that can `ref.watch` providers and rebuilds when
   they change (like an observer in Java, but wired automatically).
8. **`test/app_test.dart`**: `testWidgets` builds the app in a fake screen (no device needed), `pumpAndSettle`
   waits for animations, and `find.text` plus `expect` check what's shown. The last test uses a `ProviderContainer`
   directly, which is how you test providers without any UI.

Commands:
```
flutter pub get
dart run build_runner build
flutter analyze
flutter test
flutter run -d windows
```
Note: build_runner 2.17 removed `--delete-conflicting-outputs`; it now prints a warning and ignores it.
Local Android builds need JDK 17+. Android Studio's bundled JDK works; the `java` on your PATH is 11.

---

## Part 1: Inventory, login, permissions (Phase 1, v0.2.0)

Phase 1 replaces the Hello screen with: first-run shop setup → staff login → a home screen that only shows
what you're allowed to do. Products, stock-in and scanning come next.

### 1.1 Money and quantities (`lib/src/core/`)

1. **`fixed_point.dart`**: parses "1,234.50" into an integer number of hundredths (or thousandths) without
   ever using `double`. Doubles can't store 0.1 exactly; in money code that slowly creates or loses cents.
2. **`money.dart`**: `extension type const Money._(int cents)`. An *extension type* is a compile-time wrapper:
   at runtime it's a plain `int` (zero cost), but the compiler won't let you pass a `Money` where a `Quantity`
   is expected. Java needs a whole class for that; Python has `NewType`, which is the closest match.
   `timesQuantity` multiplies cents by milli-units and rounds half away from zero.
3. **`quantity.dart`**: the same idea in thousandths, so you can sell 1.5 m of cable or 0.25 kg.

### 1.2 The database (`lib/src/data/`)

1. **`tables.dart`**: Drift tables are Dart classes; `build_runner` generates `database.g.dart` (git-ignored)
   with the row classes (`Product`, `User`…) and "companions" (insert/update objects where every field is optional).
   `check(...)` constraints make SQLite itself refuse bad data (negative prices, zero ledger rows).
   Enums are stored **by name**, so never rename a `Permission` or `LedgerReason` value once released.
2. **`database.dart`**: `schemaVersion` + `onCreate` (tables, append-only triggers on `stock_ledger`,
   tax-class seed: **B = VAT 16 %** is the default). `beforeOpen` turns on foreign keys; SQLite leaves them off by default.
3. **`connection.dart`**: stores the DB under the OS "application support" folder, not Documents.
4. **`database_provider.dart`**: one shared DB for the app. Tests swap in an in-memory DB.

### 1.3 Shop settings and login (`lib/src/shop/`, `lib/src/auth/`)

1. **`permission.dart`**: the list of things a person can be allowed to do, plus role presets.
2. **`pin_hasher.dart`**: bcrypt hashing on a background isolate (`Isolate.run`; like a thread, but with no
   shared memory), so the UI doesn't freeze for ~0.2 s. `validatePin` refuses `1111` and `1234`-style PINs.
3. **`session.dart`**: `Session` = who is logged in. `SessionNotifier` is a Riverpod `Notifier`:
   set `state` and every widget that watches it rebuilds.
4. **`auth_service.dart`**: `completeSetup` writes the shop and the owner in **one transaction**. `login` returns a
   *sealed* `LoginResult`; the screen's `switch` must handle every case or it won't compile. `StaffService` checks
   the *actor's* permission on every call, so hiding a button is never the only protection.
5. **`shop_settings_repository.dart`**: name, theme colour, logo (stored as bytes in the DB, max 1 MB).

### 1.4 Screens

- **`app.dart` → `AppGate`**: one `switch` decides the screen. No settings yet → `SetupWizard`; nobody
  logged in → `LoginScreen`; otherwise → `HomeScreen`. Locking the till pops any open screens.
  The app theme is rebuilt from the saved colour, so a change shows immediately.
- **`pin_pad.dart`**: a `StatefulWidget` keypad. `Focus(onKeyEvent: ...)` also accepts the physical keyboard.
- **`setup_wizard.dart`**, **`login_screen.dart`**, **`home/home_screen.dart`**, **`staff_screen.dart`**,
  **`shop_settings_screen.dart`**: `ConsumerStatefulWidget`s. A `TextEditingController` holds a field's text
  and must be disposed, like closing a Java stream.
- **`ui/common.dart`**: `runGuarded` turns `AuthInputException` and `PermissionDenied` into a message bar
  instead of a crash.

### 1.5 Inventory (`lib/src/inventory/`)

1. **`core/errors.dart`**: `UserInputException`, the one error type screens show as a message.
   `AuthInputException` now extends it.
2. **`core/tax.dart`**: `vatInInclusive` works out the VAT inside a VAT-inclusive price using integer maths.
3. **`inventory_service.dart`**: products, barcodes and the ledger. Stock on hand is a `SUM()` over the ledger,
   computed in SQL by a `LEFT JOIN … GROUP BY`. Searching passes the text as a *bound parameter*, never pasted
   into SQL. `_validate` turns DB rules into friendly messages *before* writing. `stockIn`/`adjust` only
   ever INSERT; the triggers refuse anything else.
4. **`inventory_widgets.dart`**: `StreamProvider.autoDispose.family` creates one live query per filter. The filter is a
   *record* `({search, includeInactive, lowOnly})`, and records compare by value, so equal filters share one query.
   `ScanSearchField` is where USB scanners type.
5. **`camera_scan.dart`**: `mobile_scanner` camera screen. `cameraScanSupported` hides the button on Windows,
   which the plugin doesn't support.
6. **Screens**: `products_screen.dart`, `product_editor.dart`, `stock_in_screen.dart`, `stock_levels_screen.dart`.

**Barcode scanners (keyboard wedge).** The pilot shop's Metrologic MS9540 acts as a USB keyboard: it types the
digits and then Enter. So scanning needs no code, just a focused text field with `onSubmitted`. The danger is the
opposite case: a scan landing in a field that isn't meant for barcodes. That's why the PIN pad drops more than
6 digits, the quantity box treats 8+ digits as a scan, and the service caps one movement at 100,000 units.

Widget tests (`test/app_test.dart`, `test/ui/`) run the **real app** against an in-memory DB with a fake
(instant) PIN hasher. They tap buttons by `Key` and check what's on screen. See `test/support/test_app.dart`.

User-facing instructions for shop staff are in **`docs/User_Guide.md`**.

### 1.6 Languages (English / Kiswahili)

- **`lib/l10n/app_en.arb`** is the master list of screen text; **`app_sw.arb`** has the same keys in Kiswahili.
  `flutter gen-l10n` (also run by `pub get`) turns them into `AppLocalizations` with one typed method per text, e.g.
  `l10n.loginWrongPin(3)`. `{count, plural, =1{...} other{...}}` is ICU plural syntax, so "1 attempt" and "3 attempts"
  both read correctly.
- **`ui/labels.dart`**: `context.l10n` shortcut, plus translated names for database enums (permissions, roles,
  ledger reasons, colours). The database stores the stable English *name*; only the display is translated.
- **Per-person language**: `users.language_code` (added in schema **v2**), set from the account menu
  (`StaffService.setOwnLanguage`).

**Migrations, the lesson learned.** I first added `language_code` by editing schema v1 in place. Any database
already created with v1 (like the owner's local test shop) then crashed with "no such column". The rule now has
no exceptions: every schema change bumps `schemaVersion` and adds an `if (from < N)` step in `onUpgrade`.
`test/data/database_test.dart` builds a v1-shaped file and checks it upgrades with its data intact. It's the
same idea as Flyway/Alembic numbered migrations in Java/Python.
  `DukaPosApp` uses the logged-in person's language, otherwise the device's.
- **`test/l10n_test.dart`** fails if a Swahili key or placeholder is missing.
- Known gaps: messages thrown by services (`UserInputException`) are still English. Translating them needs
  message codes, which is planned. The Swahili text is a draft and needs a native speaker's review.

---

## Part 2: Checkout and payments (Phase 2)

### 2.1 Cash sales (Phase 2a, `lib/src/sales/`)

1. **Schema v3** (`tables.dart`, `database.dart`): `sales` (header: status, cashier, total, VAT, times, cancel info),
   `sale_lines` (a *snapshot* of name, unit, price, tax code and rate at the moment of sale), `payments`.
   Lines and payments get the same append-only triggers as the stock ledger. Two foreign keys from `sales` to
   `users` (cashier, canceller) need `@ReferenceName`, or Drift can't name the reverse lookups.
   The upgrade step is `if (from < 3) { createTable(...) }`, with its own v2→v3 test.
2. **`sales_service.dart`**:
   - `Cart` / `CartLine` are immutable values: `add` returns a *new* cart (like Java records or Python frozen
     dataclasses). That makes the Riverpod `CartNotifier` trivial: `state = state.add(p)`.
   - `checkoutCash` re-reads every product **inside the transaction**, so the price saved is the price in the
     database right now, not what a screen cached. Sale, lines, payment and `-qty` ledger lines are written in
     **one** `transaction`: if anything throws, SQLite rolls everything back (Java `@Transactional`, Python
     `with conn:`).
   - VAT is worked out **per line** and then added up (VERIFY AGAINST OFFICIAL DOCS: KRA eTIMS VSCU specification,
     per-line vs per-receipt rounding, before Phase 3).
   - `cancelSale` changes only the sale header (status, who, why) and writes `+qty` ledger lines with reason
     `saleCancelled`. Lines and payments are untouched, so history is complete.
   - Stock may go negative: refusing a sale because the count is wrong would only make cashiers skip the till.
3. **`sales_providers.dart`**: `cartProvider` watches the logged-in user's id, so locking the till resets the cart.
   `salesOfDayProvider` is a family keyed by `DateTime` (a value type, so the same day shares one query).
4. **Screens**: `sell_screen.dart` (scan field keeps focus; `_QuantityDialog` and `CashPaymentDialog` are
   `State` classes that *own* their `TextEditingController`. Disposing a controller right after `showDialog`
   returns crashes, because the dialog is still drawn while it animates closed). `sales_screen.dart`: day list,
   details, `CancelSaleDialog`.
5. **Scanner guard**: the cash box treats 8+ digits as a scan (`looksScanned`), like the stock-in quantity box.

Tests: `test/sales/sales_service_test.dart` (maths, atomicity, snapshot, permissions, cancel),
`test/ui/sell_screen_test.dart`, `test/ui/sales_screen_test.dart`. `test/support/seed_products.dart` is shared.

### 2.2 Who sees which sales

`Permission.viewAllSales` (Manager preset; the owner always has it). Without it, `SalesService.watchSales` adds
`WHERE user_id = me` in SQL and `watchSale` returns null for someone else's sale, so a cashier can't reach another
cashier's sale even by id. `cancelSale` checks the same rule.

### 2.3 Receipts (Phase 2c, `lib/src/sales/receipt.dart`)

1. **`buildReceipt`** turns a `SaleView` + `ShopSettings` into a `Receipt`: plain text rows, nothing drawn yet.
   Tests check that text; the PDF, the picture and (later) a thermal printer all print the same rows.
   VAT is grouped per tax class from the stored line VAT.
2. **`receiptPdf`** lays it out with the `pdf` package on `PdfPageFormat.roll80`: 80 mm wide, height grows with
   the content, like a till roll. It draws with **Noto Sans** bundled as an asset (`assets/fonts`, open licence):
   the PDF built-in Helvetica has no Unicode and logs a warning on every receipt. `ReceiptFonts.load` reads the
   font once and caches it; `ReceiptFonts.safe` swaps characters the font lacks (emoji) for "?", using the
   font's own character map (`TtfParser.charToGlyphIndexMap`).
3. **`ReceiptSharer`** is an *interface* with a real implementation (writes a temp file, then
   `SharePlus.instance.share`; for the picture, `Printing.raster` renders page 1 to PNG at 200 dpi) and a fake in
   tests. Same idea as `PinHasher`: platform plugins don't exist under `flutter test`, so they sit behind an
   interface that a Riverpod override swaps out.
4. **Testing gotcha:** the pdf package compresses on a background isolate. Widget tests run on a fake clock, so
   the test gives it real time with `tester.runAsync(...)` and then pumps (`letPdfFinish` in `sell_screen_test.dart`).
5. **Schema v4** adds `phone`, `location`, `kra_pin`, `receipt_footer` to `shop_settings`. The upgrade tests now
   share a `downgradeTo(db, version)` helper that strips newer tables/columns from a fresh DB.

### 2.4 M-Pesa via the Hub (Phase 2b, `hub/app/` and `lib/src/hub/`)

1. **Hub (`hub/app/`)**: FastAPI + SQLite (`PRAGMA user_version` migrations) + Fernet-encrypted per-shop Daraja
   credentials (`keys.Vault`, `daraja.DarajaClient`, `payments.Payments`). The till authenticates with `X-Api-Key`
   (only the SHA-256 hash is stored on the Hub). `POST /v1/payments/stk` sends the STK push using a per-shop secret
   callback URL (`/v1/payments/callback/{secret}`, masked in uvicorn access logs via `HideCallbackSecret`), and
   `GET /v1/payments/stk/{request_id}` falls back to Safaricom STK Query after 45 s if no callback arrived.
2. **Admin CLI (`hub/app/admin.py`)**: `create-shop`, `set-daraja` (reads secrets from env vars),
   `rotate-callback-secret`, and `new-encryption-key`. `hub/app/local.py` loads `hub/.env` for local sandbox runs.
3. **Client Hub config (`lib/src/hub/hub_config.dart`)**: stores the Hub address and per-shop API key in the OS
   secure store via `flutter_secure_storage` (`SecureHubConfigStore`), swapped for `InMemoryHubConfigStore` in tests.
   **Shop settings** lets the owner enter both and tap **Test connection** (`GET /v1/shop`).
4. **Checkout lifecycle (`SalesService`, `MpesaPaymentDialog`, schema v5)**:
   - `startMpesaSale` validates whole shillings (`Money.isWholeShillings`) and inserts `Sales` with
     `SaleStatus.awaitingPayment` without deducting stock yet.
   - `MpesaPaymentDialog` normalises Kenyan phone numbers (`normaliseKenyanPhone`), starts the STK push, stores
     `sales.mpesa_request_id`, and polls `/v1/payments/stk/{request_id}` every 3 s.
   - `completeMpesaSale` marks the sale `paid`, writes `PaymentMethod.mpesa` with the M-Pesa receipt code, and
     deducts stock; `abandonAwaitingSale` voids unpaid attempts without returning phantom stock.
   - `SaleDetailScreen` lets staff re-check status on any `awaitingPayment` sale.

---

## Part 4: Reports and metrics (Phase 4)

### 4.1 Sales reports (Phase 4a, `lib/src/reports/`)

1. **`ReportPeriod`**: a day, a Monday-to-Sunday week or a month, `from` inclusive and `to` exclusive at local
   midnight. Built only with `DateTime(y, m, d ± n)` so month ends, leap years and daylight-saving changes can't
   move a boundary (adding `Duration(days: 1)` can, in countries with DST).
2. **`ReportService.salesReport`**: four aggregate queries with drift's `selectOnly(...).addColumns([...])
   ..groupBy([...])` (SQL `GROUP BY` + `SUM`/`COUNT`): per sale status, per payment method, per cashier, and the top
   10 products. SQLite does the adding, so a busy month doesn't load thousands of rows into Dart. Rule (same as the
   Sales screen): a sale belongs to the period it was **created** in; only `paid` sales count towards money.
3. **Live updates**: `watchSalesReport` watches a tiny `SELECT 1` that declares `readsFrom: {sales, payments, ...}`;
   drift re-emits it whenever one of those tables is written, and `asyncMap` rebuilds the report. (A hand-written
   `async*` loop over `tableUpdates()` was tried first; its subscription never finished cancelling in tests.)
4. **Permission**: `viewReports` (Manager preset and the owner). Reports cover every cashier.
5. **Not yet**: profit needs the buying price copied onto each sale line at the time of sale (new column +
   schema bump + upgrade test).

---

## Later parts
Phase 3 KRA → … → Shipping to the customer.

