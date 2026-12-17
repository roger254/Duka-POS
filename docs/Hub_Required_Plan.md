# Hub required: subscription-only Duka POS

Decided 2026-12-17. Goal: a copy of the app downloaded from Play (or a copied Windows install) is
useless without a shop on the Hub with an active trial or subscription.

## Decisions

- **No Hub, no use.** The phone app starts with email sign-up (needs internet once). Local-only
  shops and demo mode are gone.
- **The phone (owner app) or the website is where a shop starts.** The Windows till never signs
  up. It joins with a 6-digit code from the owner and stays in the shop. It keeps working offline.
- **Trial:** 100 products and 2 tills (plus the owner's phone). After the trial plus a 7-day grace
  period, the shop is read-only. Paid plans lift the product limit and allow devices per plan.
- **Consolidation:** sales made while a till was offline sync when it is back online. They count
  in reports straight away but are flagged. The owner reviews and accepts them (one or all).
- **Dashboard:** the admin sets each shop's plan, paid-until date and trial flag.

## Where it is enforced

App checks can be patched out of an APK, so **the Hub is the real gate**:

| Check | App (fast, offline) | Hub (cannot be bypassed) |
|---|---|---|
| Must have a Hub shop | Sign-up or join screen before anything else | Every API call needs a shop key or device key |
| Read-only after grace | Signed licence (works offline) blocks the till | Sync refuses sales created after `grace_until`; M-Pesa prompts refused |
| Trial: 100 products | Licence `max_products`; Add product says "limit reached" | Sync refuses new products past the limit |
| Trial: 2 tills | Link-a-device says "limit reached" | Device linking refuses past `max_devices` |

A patched app could still sell offline. It could not sync, take M-Pesa, add devices or get
updates for its data, which makes it useless for a real shop.

## Status (2026-12-17)

- **A built** (#81): Hub limits, dashboard "Set plan and date", migration v14.
- **B built** (#82): sign-up required in setup, Windows join-only, locked till without a licence,
  trial product limit in the app.
- **C built** (#83): offline sales list (migration v15), `GET /v1/offline-sales`,
  `POST /v1/offline-sales/accept`, the owner's "Offline sales to check" screen and home notice.
- **Extras built**: the offline-sales list on the owner's web page (`/pay/shops/{id}/offline`);
  the sync card shows the Hub's refusals, and refused records are re-sent each sync.
- Note: existing test shops: owners connect them with "Connect with email" on the Sell screen.

## Phases

### A. Hub enforcement and dashboard
1. Billing settings `trial_max_products` (100) and trial devices (2 tills + owner phone = 3).
   The licence payload gains `max_products` (null = no limit).
2. Sync push: refuse new `products` over the limit on trial. Refuse `sales` created after
   `grace_until` or while suspended. Answer with a clear error the app can show.
3. Device linking: check `max_devices` (already there; check it counts the owner's phone).
4. Dashboard shop page: set the plan, the paid-until date and the trial flag. Each change is
   written to the payment ledger as source `admin` with a note (append-only).

### B. App: Hub required
1. First run on the phone: email sign-up (existing screen) creates the Hub shop and this device.
   The local setup wizard only fills in shop details after that.
2. First run on Windows: "Join a shop" with a code only. No sign-up and no local shop.
3. No licence means the till stays locked (except on the sign-up and join screens).
4. Add product: blocked at `max_products` with an upgrade message (no prices in the Play build).
5. Existing local test shops: the owner is asked to connect the shop to the Hub (email sign-up,
   which keeps the local data), or to wipe it.
6. Turn off open sign-up (`HUB_OPEN_SIGNUP`, `DUKA_AUTO_HUB_SIGNUP`). Email sign-up is the only way in.

### C. Consolidating offline sales
1. Hub: a sale counts as "offline" when it reached the Hub more than 10 minutes after it was
   made. Table `sale_reviews` (shop, sale uuid, accepted_at, accepted_by).
2. API for the owner's phone: list unconsolidated sales (till, time made, time synced, total,
   cashier), accept one, accept all.
3. App: an "Unconsolidated sales" screen for the owner, plus a badge on home when there are any.
4. Later: the same list on the owner's web page (`/pay` sign-in).
