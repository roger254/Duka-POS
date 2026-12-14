# Duka POS — User Guide

This guide is for **shop owners and staff**. It explains how to use Duka POS day to day.
It grows with each release. Sections marked *(coming soon)* are not in the app yet.

---

## 1. First-time setup (owner, once per till)

The first time Duka POS opens, it asks you to set up the shop. This takes about two minutes.

**Step 1 — Your shop**
1. Type the **shop name** (for example *Mama Njeri Electricals*). It appears at the top of every screen and, later, on receipts.
2. Pick a **theme colour**. The screen changes colour straight away so you can see how it looks.
3. Optional: tap **Choose logo** and pick an image (PNG or JPG, under 1 MB). A square logo looks best.
4. Tap **Next**.

**Step 2 — The owner account**
1. Type **your name**.
2. Choose a **PIN** of 4 to 6 digits and type it twice.
   - Easy PINs are refused: all the same digit (`1111`) or a run (`1234`, `9876`).
   - Keep the owner PIN secret. The owner can do **everything**, including adding staff.
3. Tap **Finish setup**. You are now logged in and see the home screen.

> You can change the name, colour and logo later under **Shop settings**.

---

## 2. Logging in

1. Tap your name on the **"Who is using the till?"** screen.
   (If the owner is the only account, this step is skipped.)
2. Type your PIN on the keypad and press **OK**. On a computer you can also type the digits on the keyboard and press **Enter**.

**Wrong PIN?** You get 5 tries. After that, that account is locked for 30 seconds. Each further wrong PIN doubles the wait, up to 5 minutes.
Other people can still log in while one account is locked.

**Not you?** Tap **Not you? Choose another person**.

---

## 3. The home screen

You only see the buttons you are allowed to use. A cashier, for example, sees **Sell** and **Stock levels**, but not **Staff**.

| Button | Who sees it | Status |
|---|---|---|
| Sell | "Make sales" | *(coming soon — Phase 2)* |
| Products | "Add and edit products" | *(coming soon)* |
| Receive stock | "Receive stock" | *(coming soon)* |
| Stock levels | "View stock levels" | *(coming soon)* |
| Reports | "View reports and metrics" | *(coming soon — Phase 4)* |
| Staff | "Manage staff and permissions" | Available |
| Shop settings | "Manage staff and permissions" | Available |
| Backup | "Back up and restore data" | *(coming soon — Phase 6)* |

**Top right:**
- 👤 **Account menu → Change my PIN**: type your current PIN, then the new PIN twice.
- 🔒 **Lock**: logs you out. **Always lock the till when you walk away.**

---

## 4. Managing staff (owner or anyone with "Manage staff")

Open **Staff** from the home screen.

**Add a person**
1. Tap **Add staff**.
2. Type their **name** and a **starting PIN**. Tell them the PIN, and ask them to change it with *Change my PIN*.
3. Pick a role to start from, then tick or untick individual permissions if needed:
   - **Cashier**: make sales, view stock levels.
   - **Storekeeper**: receive stock, add/edit products, view stock levels.
   - **Manager**: everything except managing staff and backups.
4. Tap **Add**.

**Change what someone can do:** tap their name, change the ticks, then tap **Save permissions**. The change applies **the next time they log in**.

**Forgot PIN:** tap their name, then **Set a new PIN**.

**Someone leaves:** tap their name, then **Deactivate**. They can no longer log in, but their past sales and stock records stay. You can **Reactivate** them later.

**Rules that protect the shop:**
- The owner always has every permission and cannot be deactivated.
- Only the owner can change the owner's PIN.
- You cannot deactivate yourself.

> ⚠️ Giving someone **"Manage staff and permissions"** lets them give themselves any permission. Only give it to people you fully trust.

---

## 5. Shop settings

Open **Shop settings** to change the shop name, theme colour or logo, then tap **Save**.

---

## 6. Where is my data?

Everything is saved **on this device**. Nothing needs the internet yet.
Backups are coming in Phase 6. Until then, **do not uninstall the app**: uninstalling deletes the shop data.

---

## Glossary

- **PIN**: your secret 4–6 digit code. Never share it.
- **Permission**: one thing a person is allowed to do (for example *Make sales*).
- **Role**: a ready-made set of permissions (Cashier, Storekeeper, Manager).
