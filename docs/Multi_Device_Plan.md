# Multi-Device Sync, Invites & Phone Access Plan

Status as of 2026-12-15. Pick up from the first unchecked phase below.

## Agreed decisions
- **Offline-first sync via the Python Hub (`hub/`):** Every device keeps its own Drift SQLite DB. Never sync raw `.sqlite` files; sync records as events/rows through the Hub.
- **Negative stock on concurrent offline sales:** Allowed when two offline devices sell the last unit at the same time; flagged for the owner to reconcile so no real sale is lost.
- **Receipt numbers:** Once multi-device sync starts, use a per-device prefix (e.g. `TILL1-0042` / `PH2-0015`) so two offline devices never collide. The Hub assigns `TILL<n>` / `PH<n>`, counted per device type, when an invite is redeemed.
- **Staff invites:** One-time 6-digit code + QR code first. Email invites later.
- **Phone access control:** Staff phones require owner/manager approval before selling. Approval issues a time-limited shift pass expiring at shop closing time (`Africa/Nairobi` by default), enforced locally even offline. Owner can revoke anytime.
- **Notifications:** Start with an in-app pending approval card on the Dashboard, then add Firebase Cloud Messaging (FCM) push notifications with Accept/Decline actions.
- **Schema rule:** Always bump `schemaVersion` with an `onUpgrade` step and an upgrade test. Never edit an existing version in place.

---

## Phases (small PRs into `development`)

### 1. Shift logs (local first) — **DONE (schema v10, `feature/shift-logs`)**
- Schema **v10**: add `shift_logs` table (`id`, `user_id`, `event` [`login` | `logout`], `occurred_at`, `device_label` nullable, `note` nullable) with an index on `occurred_at`.
- `onUpgrade` `from < 10` creates `shift_logs` + upgrade test in `test/data/database_test.dart`.
- Repository: `ShiftLogRepository` (`record`, `watchRecent`).
- Hooked into `SessionNotifier.signIn` / `signOut`.
- UI: **Shift logs** screen opened from the clock icon in **Staff** appBar (Today / Yesterday / Last 7 days + staff filter).
- Per-staff view: tapping a person in **Staff** shows their recent sales (with paid total & tap-to-open receipt) and recent login/logout activity (`StaffActivitySection`).
- l10n strings in both `lib/l10n/app_en.arb` and `lib/l10n/app_sw.arb`.
- Docs: updated `CHANGELOG.md` and `docs/User_Guide.md`.

### 2. Hub device registry & one-time invites — **DONE (Hub: PR #32; app: `feature/join-shop`, PR #33)**
- App: Staff → person → **Link a device** (code + QR + countdown); first-run **Join an existing shop** (scan QR or type
  Hub address + code; token in secure store); a joined device without shop data shows **Linked to <shop>** until
  Phase 3 sync; Shop settings → **Linked devices** with Revoke. No app schema change.
- Still open for Phase 3: joined devices need device-token auth on the sync endpoints (today only `/v1/device/me`).
- Done on the Hub: schema v2 (`devices`, `invites`, `invite_attempts`), endpoints below, tests in `hub/tests/test_devices.py`.
- Invite codes are unique only among unused invites; expired unused invites are purged when a new one is made.
- Redeem is rate limited: 10 wrong codes per client address and 200 overall per 15 minutes (HTTP 429). Behind a reverse proxy all callers share the proxy address, so the overall cap is what limits guessing there.
- A used or wrong code both answer 404, so used codes can't be told apart from wrong guesses.
- Hub (`hub/`):
  - `devices` table (`id`, `shop_id`, `name`, `device_type` [`till` | `phone`], `token_hash`, `created_at`, `last_seen_at`, `revoked_at`).
  - `invites` table (`id`, `shop_id`, `user_id`, `code_hash`, `expires_at`, `used_at`, `created_by_user_id`).
  - Endpoints: create invite (owner/manager), redeem invite (returns device token + initial shop snapshot), list/revoke devices.
- Flutter app:
  - Setup/Welcome offers **Join an existing shop** (enter 6-digit code or scan QR on phone/macOS).
  - Staff screen: **Link device / Invite** dialog showing the 6-digit code + QR + expiry countdown.
  - Device list in Shop settings with **Revoke** button.

### 3. Hub sync v1 (append-only events + pull cursor)
- Schema **v11**: add `uuid` / `device_id` / `synced_at` columns where needed, plus `receipt_prefix` on device config and `sync_state` table for the Hub cursor.
- Append-only push (idempotent by `uuid`): `sales`, `sale_lines`, `payments`, `stock_ledger`, `shift_logs`.
- Master-data push/pull (last-write-wins with `updated_at` / version): `products`, `tax_classes`, `users`, `shop_settings`.
- Allow slightly negative stock during sync apply; surface a **Negative stock — reconcile** badge/filter on Stock levels & Dashboard.
- Periodic background sync when online + manual **Sync now** status indicator next to the Hub dot.

#### Design note (2026-12-15, branch `feature/hub-sync`)

**Identity.** Local integer ids stay as each device's primary keys (no rewrite of existing code or
foreign keys). Every synced row also gets a `uuid` (TEXT, unique), which is its identity across
devices. Payloads refer to other rows by uuid (`sale.user_uuid`, `line.product_uuid`, ...). A device
maps uuid → local id when applying pulled rows. UUIDs are random v4, made with `Random.secure()`, so
no new package is needed.

**Auth.** All sync endpoints take `X-Device-Token`, never the shop API key. The owner's till registers
itself once (`POST /v1/devices/self` with the shop API key) and gets its own token and prefix
(`TILL1`), so every device syncs the same way and can be revoked the same way. Revoked device = 401.

**Hub storage.** One generic table, `sync_records(shop_id, entity, uuid, payload_json, seq,
device_id, received_at)`, unique on `(shop_id, entity, uuid)`. The Hub doesn't need the relational
model in v1. `seq` is a per-Hub increasing number, set on every accepted insert or change.
- **Push** `POST /v1/sync/push`: a batch of `{entity, uuid, payload}`, idempotent by uuid.
- **Pull** `GET /v1/sync/pull?since=<seq>&limit=500`: returns rows with `seq > since`, oldest first.
  The device stores the last seq as its cursor and skips its own rows.

**Merge rules per entity.**
| Entity | Rule |
|---|---|
| `stock_ledger`, `sale_lines`, `payments`, `shift_logs` | Append-only. The first push of a uuid wins; repeats are ignored. Stock level = sum of ledger, so it converges by itself, and negative stock is allowed and flagged. |
| `sales` | Status only moves forward: awaiting → paid → cancelled. The Hub keeps the further-along status, so a cancel is never lost. Other fields are fixed once paid. |
| `products`, `product_barcodes`, `tax_classes`, `users` (+ permissions, PIN hash), `shop_settings` | Last write wins, in order of arrival at the Hub (Hub `seq`, not device clocks, which can be wrong). |
| Product photos | Not synced in v1 (size). |

**Receipt numbers.** New `sales.receipt_number` = `<prefix>-<n>` (e.g. `PH1-0042`), with `n` counted per
device. Sales made before linking keep their current number.

**App schema v11** (one migration + upgrade test). *Revised while building it:* the append-only
tables refuse every UPDATE, so "pushed" can't be a column on them. What changed is tracked in an
outbox instead:
- `uuid` TEXT on tax_classes, products, stock_ledger, users, sales, sale_lines, payments,
  shift_logs. New rows get one in Dart (`clientDefault(newUuid)`). Existing rows were filled by the
  migration (SQLite `randomblob`, with the append-only guard lifted for that one statement). Each
  has a unique index.
- Barcodes travel inside their product's record and permissions inside their person's record, so
  they need no uuid (and barcode deletes need no special case).
- `sales.receipt_number` (nullable).
- `sync_state(key, value)`: `enabled`, `applying`, pull cursor, receipt prefix and counter.
- `sync_outbox(entity, row_id)`, filled by AFTER INSERT/UPDATE/DELETE triggers only while
  `enabled` exists and `applying` doesn't (no outbox on a till that never links, no echo of pulled
  rows). The first sync pushes every row once, then only the outbox.

**Hub schema v3:** `sync_records` and `devices.self_registered`.

**Order of PRs:** (a) Hub sync endpoints + tests (**done**: `hub/app/sync.py`, `POST /v1/devices/self`,
`POST /v1/sync/push`, `GET /v1/sync/pull`, Hub schema v3, `hub/tests/test_sync.py`) → (b) app schema v11 + uuid backfill + upgrade test (**done**, PR #37) →
(c) push engine + Sync card (**done**, PR #38: `lib/src/sync/sync_engine.dart`) → (d) applying pulled rows, a joined phone fills up
(**done**: `lib/src/sync/sync_apply.dart`; pull before push; unsent local LWW changes are kept; seeded VAT rates and
same-name people are adopted by code/name; a missing parent stops the pull without moving the cursor; auto sync every
2 min) → (e) negative-stock flag + receipt prefixes (**done**: `ProductView.isNegative`, Stock levels "Below zero"
filter, `SalesService._nextReceiptNumber` with `receipt_counter:<prefix>` in sync_state, kept across unlinking).

### 4. Phone shift approval + closing time
- Shop settings: opening/closing hours (`open_time`, `close_time`, timezone default `Africa/Nairobi`).
- Hub: `shift_requests` table (`id`, `shop_id`, `device_id`, `user_id`, `status` [`pending` | `approved` | `declined` | `revoked`], `expires_at`, `decided_by_user_id`, `decided_at`).
- Phone Sell screen requests approval when no valid unexpired pass exists.
- Signed/stored local shift pass with server-time offset guard so closing-time lock works even if the phone goes offline.
- Owner/manager sees pending requests in a Dashboard card (Approve / Decline) and can revoke active phone shifts.

**Design note (as built):** people are identified by their synced `uuid` (`user_uuid`,
`decided_by_user_uuid`) instead of local ids. A phone asks with its device token (`POST /v1/shifts`,
`GET /v1/shifts/{id}`). Deciding (`GET /v1/shift-requests`, `POST /v1/shift-requests/{id}/decide`) needs
the shop API key, which only the main till holds, so a phone can never approve itself. The Hub also checks
the approver is the owner or has `manageUsers`, and that nobody approves their own shift. A pass ends at
the synced `close_time` (Kenya time, UTC+3, no DST), or midnight if unset or past. Unanswered requests
lapse after 1 hour. Every answer includes `server_time`. Approving from the owner's phone (with their PIN)
waits for Phase 5.

**Phone side (step c, as built):** `lib/src/shifts/` - `ShiftGate` wraps Sell on a linked phone; the
`ShiftPass` (secure storage) keeps request id, user uuid, status, `expires_at`, the Hub-minus-phone
clock offset and the latest phone time seen. Expiry is judged on Hub time; a clock set back more than
2 minutes stops the pass until the Hub answers again. Waiting requests are checked every 5 s, approved
shifts every 30 s (offline: local check only). Owner and managers (`manageUsers`) are not gated: they
are the approvers and the Hub refuses self-approval.

**Order of PRs:** (a) Hub shift requests + tests (Hub schema v4, **done**, PR #41) → (b) app schema v12:
opening and closing hours in Shop settings, synced (**done**, PR #42) → (c) phone Sell asks for approval
and keeps a pass with a clock guard (**done**, PR #43) → (d) Dashboard card on the till: approve, decline,
revoke (`lib/src/shifts/phone_shifts_card.dart`; on the Dashboard only while non-empty, always in Shop
settings; polls every 15 s while on screen).

### 5. Push notifications (FCM)
- Free Firebase project (no paid publishing required).
- Hub sends FCM data/notification payload to registered owner/manager device tokens when a phone requests access.
- Notification actions for **Approve** / **Decline** (falling back to opening the Dashboard approval card).
- Later: optional email invites using the same `invites` table.

**Built before Firebase (as built):** Hub schema v5 adds `push_tokens` (one per device, with the
person logged in) and `pin_attempts`. `app/push.py` has a `PushSender` interface; the Hub uses
`LogPushSender` (logs only) until an FCM sender is added. A new shift request (not a repeat ask)
is sent to approvers' tokens on other live devices, after the response, and a failing sender never
fails the request. Approvers can decide on their own linked phone: `GET /v1/device/shift-requests`
and `POST /v1/device/shift-requests/{id}/decide` take the device token plus the approver's PIN,
checked with bcrypt against the synced `pin_hash`; 5 wrong PINs per device or per person in
15 minutes block it. In the app, `PhoneShiftsCard` uses the device token on a linked phone and asks
for the PIN on each decision.

**FCM (as built, Firebase project `duka-pos-74b7f`):** Hub `FcmPushSender` signs an RS256 JWT with
the service account, swaps it at `https://oauth2.googleapis.com/token` (scope
`firebase.messaging`), reuses the access token until 5 min before expiry, and calls
`POST /v1/projects/{id}/messages:send` with `token`, string `data`, a notification and
`android.priority = high`; a 404 (or a 400 about the registration) drops the token. Settings:
`FCM_PROJECT_ID`, `FCM_SERVICE_ACCOUNT_FILE` (a path; Docker mounts `hub/secrets/` at
`/run/secrets`). The app's `lib/src/push/push_client.dart` starts Firebase on Android only,
registers the token when an approver logs in (kept on lock, cleared when a non-approver logs in),
and pings the Phone shifts card on pushes. `google-services.json` is git-ignored and the Gradle
plugin only warns without it, so CI and other PCs build without push.

**Not done:** Approve/Decline buttons inside the notification (deciding needs the PIN, so the
notification opens the app instead), iPhone (paid Apple account), and CI release builds with
`google-services.json` from a secret (`<GOOGLE_SERVICES_JSON_BASE64>`).
