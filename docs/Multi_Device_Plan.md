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

### 4. Phone shift approval + closing time
- Shop settings: opening/closing hours (`open_time`, `close_time`, timezone default `Africa/Nairobi`).
- Hub: `shift_requests` table (`id`, `shop_id`, `device_id`, `user_id`, `status` [`pending` | `approved` | `declined` | `revoked`], `expires_at`, `decided_by_user_id`, `decided_at`).
- Phone Sell screen requests approval when no valid unexpired pass exists.
- Signed/stored local shift pass with server-time offset guard so closing-time lock works even if the phone goes offline.
- Owner/manager sees pending requests in a Dashboard card (Approve / Decline) and can revoke active phone shifts.

### 5. Push notifications (FCM)
- Free Firebase project (no paid publishing required).
- Hub sends FCM data/notification payload to registered owner/manager device tokens when a phone requests access.
- Notification actions for **Approve** / **Decline** (falling back to opening the Dashboard approval card).
- Later: optional email invites using the same `invites` table.
