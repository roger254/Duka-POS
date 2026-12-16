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

When the app opens you may first see a short animated **welcome tour** showing what Duka POS can do. Tap
**Get started** or **Skip** to go to login. Owners can switch the tour off in **Shop settings → Login screen**.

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
| Dashboard | "View reports and metrics" | Available (today's summary and shortcuts) |
| Sell | "Make sales" | Available (cash and M-Pesa) |
| Sales | "Make sales" | Available |
| Products | "Add and edit products" | Available |
| Receive stock | "Receive stock" | Available |
| Stock levels | "View stock levels" | Available |
| Reports | "View reports and metrics" | Available (sales reports) |
| Staff | "Manage staff and permissions" | Available |
| Shop settings | "Manage staff and permissions" | Available |
| Backup | "Back up and restore data" | Available (backups and restore) |

**Dashboard** (owners and managers): shows today's key figures (takings, sales, average, profit), shortcuts to every
screen you are allowed to open, and cards for the takings chart, latest sales, low stock, best sellers, stock in
and out, and payment methods. Tap the **Customise dashboard** icon in the top bar (or go to **Shop settings →
Dashboard**) to switch cards on or off and drag them into any order. The layout is saved for the whole shop.

**Top right:**
- 👤 **Account menu → Change my PIN**: type your current PIN, then the new PIN twice.
- 👤 **Account menu → Language**: choose **English** or **Kiswahili**. Each person's choice is remembered and
  comes back every time they log in. The login screen itself follows the computer's language.
  (Some error messages are still English only.)
- 🔒 **Lock**: logs you out. **Always lock the till when you walk away.**
- ☀/🌙 **Light / Dark**: switches the look. Each person's choice is remembered (dark until you choose).

**On a wide screen** (a till PC or a large tablet, 840 pixels or wider) the buttons become a **sidebar** on the
left, grouped under **Menu** and **Account**. The chosen screen opens beside it, and owners and managers start on
**Dashboard** (cashiers start on **Sell**). The arrow at the top of the sidebar shrinks it to icons only (hover
over an icon to see its name). At the bottom of the sidebar are the account menu, Lock, and the **Light | Dark**
switch.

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

**Shift logs & activity:** tap the **clock icon** at the top right of **Staff** to see who logged in and locked
the till for **Today**, **Yesterday** or the **Last 7 days**, and filter by person. Tap any person's card to see
their **recent sales** (with paid total and tap-to-open receipt) and **recent login/logout activity**.

**Linking a phone or another till (needs the M-Pesa Hub set up in Shop settings):**
1. On your till: **Staff**, tap the person, then **Link a device**. Choose **Phone** or **Till** and tap
   **Get a code**. A QR code and a 6-digit code appear; they work once and expire after 15 minutes.
2. On the new device: install Duka POS, open it and tap **Join an existing shop**. Scan the QR code, or type
   the Hub address and the 6-digit code, give the device a name and tap **Join**.
3. The new device shows **Linked to** your shop and copies the shop's products, staff and sales from the Hub
   (your main till must have **Shop settings → Sync with the Hub** turned on). Then it shows the login screen.

**Shifts on phones:** a cashier who opens **Sell** on a phone taps **Ask to start a shift**. The owner or a
manager approves it on the main till; the phone can then sell until **closing time** (Shop settings →
**Opening hours**; midnight if not set). The phone locks again at closing time, if the shift is ended from the
main till, or if the phone's clock is changed. The owner and managers can sell on a phone without asking.

To answer on the main till: a **Phone shifts** card appears at the top of the **Dashboard** while someone is
waiting — tap **Approve** or **Decline**. Running phone shifts show "selling until 19:00" with **End shift**.
The same card is always in **Shop settings** (below Linked devices). It refreshes every 15 seconds and only
shows for the owner or someone allowed to manage staff, once the Hub is set up.

Away from the till? Log in on **your own linked phone** as the owner or a manager: the same **Phone shifts**
card is on its Dashboard. Each Approve, Decline or End shift asks for **your PIN**. After 5 wrong PINs, wait
15 minutes.

**Notifications (Android):** the first time the owner or a manager logs in on their Android phone, it asks to
allow notifications — say **Allow**. From then on a **Shift request** notification arrives whenever a staff phone
asks to start a shift, even while your phone is locked. Tap it, log in, and open the **Dashboard** to Approve or
Decline. If a cashier logs in on that phone, it stops getting these notifications until you log in again.

To stop a lost or old device: **Shop settings → Linked devices → Revoke**.

**Rules that protect the shop:**
- The owner always has every permission and cannot be deactivated.
- Only the owner can change the owner's PIN.
- You cannot deactivate yourself.

> ⚠️ Giving someone **"Manage staff and permissions"** lets them give themselves any permission. Only give it to people you fully trust.

---

## 5. Shop settings

Open **Shop settings** to change the shop name, theme colour or logo, then tap **Save**.

- **Login screen**: choose a **background picture** for the welcome panel and tour (shrunk automatically and tinted
  in the shop colour so text stays readable), and switch the **welcome tour** on or off when the app starts.
- **Dashboard**: switch Dashboard cards on or off and drag to reorder them. Changes save straight away for the
  whole shop.

**Receipt details** (all optional) are printed at the top and bottom of every receipt: **phone**, **location**,
**KRA PIN** (looks like P051234567X), and a **message** for the bottom (e.g. *Karibu tena*).

**Opening hours** (optional): when the shop opens and closes, in 24-hour time (e.g. **08:00** and **19:00**).
Once phones are used for selling, a shift you approve for a phone ends at closing time (at midnight if no
closing time is set).

---

## 6. Barcode scanner

Duka POS works with any **USB barcode scanner that acts like a keyboard**. The first shop uses a
**Metrologic MS9540 VoyagerCG** (it reads normal 1D product barcodes, not QR codes).

**Setting it up (once):**
1. Plug the scanner into a USB port on the till. No driver or software is needed.
2. Open Notepad and scan any product. The number should appear, **and the cursor should jump to a new line**.
   - If the number appears but the cursor doesn't move to a new line, the scanner isn't sending "Enter" after each scan.
     Duka POS still works, but you'll have to press Enter yourself after every scan.
     The scanner's manual has setup barcodes to turn on the Enter ("CR") suffix.
   - If wrong characters appear, the scanner's keyboard country must match the computer's (usually US).

**Using it:** in Duka POS, scan whenever you see the search box with the 🔍/barcode icon. The box
is selected automatically. On a phone or Mac, tap the 📷 camera button in that box to scan with the camera instead.

**Safety:** if someone accidentally scans on the login screen, Duka POS ignores it (it doesn't count as a wrong PIN).
If a barcode is scanned into a quantity box, Duka POS switches to that product instead of using the number as a quantity.

---

## 7. Products ("Add and edit products")

Open **Products**, then tap **New product**.

| Field | What to enter |
|---|---|
| Product name | As customers and staff know it, e.g. *Cable 2.5mm red* |
| Selling price | The price the customer pays, **VAT included**. The app shows how much of it is VAT. |
| Tax class | Leave **B – VAT 16%** for normal goods. Ask your accountant about exempt or zero-rated items. |
| Sold per | `pc` (piece), `m` (metre), `kg`, `roll`, `pack`… Decimals are allowed, e.g. 2.5 m. |
| Buying price | Optional. Used later for profit reports. |
| Warn when stock falls to | Optional. The product appears under **Low stock** when it gets this low. |
| Shop code / SKU | Optional. Your own code. |
| Barcodes | Scan the product (or type the number and press Enter). A product can have several barcodes. |

To **change** a product, tap it in the list. Products are never deleted, because their history must stay.
Instead, switch **Active** off. It then disappears from lists. Tick **Show deactivated products** to find it again.

---

## 8. Receiving stock ("Receive stock")

Use this when a delivery arrives.
1. Optional: type the supplier's **delivery note / invoice number**. It stays filled in for every item of this delivery.
2. **Scan** an item (or type part of its name and tap it).
   - If nobody has that barcode yet, the app offers to **create the product** with the barcode filled in.
3. Type the **quantity received** and, if you know it, the **buying price**. Press **Add to stock**.
4. Scan the next item. Everything received appears under **Received now**.

---

## 9. Stock levels ("View stock levels")

Shows how much of every product is in the shop. Tap **Low stock** to see only what needs reordering.
Tap a product to see **every movement** (received, adjusted, and later sold), with who did it and when.

**Adjusting stock** (needs "Adjust stock"): for damage, loss, theft or a counting mistake.
Open the product, tap **Adjust**, choose **Remove** or **Add**, type the quantity and a **reason**, then tap **Save**.
Nothing is ever erased. A correction is a new line in the history, so the owner can always see what happened.

---

## 10. Selling ("Make sales")

Open **Sell**. The search box is always ready for the scanner.
1. **Scan** each item. Scanning the same item again adds one more.
   Without a barcode: type part of the name and tap the product.
2. To change a quantity (e.g. 2.5 m of cable), **tap the line**, type the quantity and tap **Save**.
   Quantity **0** or the **✕** removes the item. The 🛒 button at the top clears the whole sale.
3. A **red line** ("Only 2 pc in stock") means the stock count is lower than what you're selling.
   The sale is still allowed, because the goods are in the customer's hand, but tell the owner: the count needs checking.
4. To pay by **Cash**: tap **Cash**, type the amount the customer gave you (or tap **Exact**, 500, 1,000…),
   check the **change**, and tap **Complete sale**.
5. To pay by **M-Pesa** (once the Hub is set up in **Shop settings**): tap **M-Pesa**, type the customer's
   Safaricom number (e.g. `0712 345678`), and tap **Send prompt**. Ask the customer to enter their M-Pesa PIN.
   When Safaricom confirms, the sale completes automatically and shows the M-Pesa receipt code.
   *(Note: M-Pesa only accepts whole shillings with no cents.)*
6. The **Sale complete** window shows the **change** (for cash) or the **M-Pesa receipt code**.
7. If the customer wants a receipt, tap **Receipt (picture)** and choose **WhatsApp** (or tap **Receipt (PDF)**
   for email or saving). Then tap **New sale** (or press Enter).

You can also send a receipt later: open **Sales**, tap the sale, then tap a receipt button.

Prices already **include VAT**; the total shows how much of it is VAT.

---

## 11. Sales and cancelling a sale

Open **Sales** to see today's sales: number, time, cashier, items and amount. Use **‹ ›** to see other days.
A cashier sees **only their own sales**. The owner, and anyone given **"See every cashier's sales"** (Managers
have it), sees everyone's.
The line at the top shows the number of sales and the day's total. Cancelled sales stay in the list (crossed out)
and unpaid M-Pesa prompts show as **Awaiting M-Pesa**; neither is counted in the day's total. Tap a sale to see
its items, VAT, and how it was paid (cash or M-Pesa receipt code), or to tap **Check M-Pesa status** on a pending M-Pesa sale.

**Cancelling** (needs "Cancel sales and refund"; Managers have it): open the sale, tap **Cancel sale**, type the
**reason** and confirm. The items go **back into stock** and you give the money back to the customer.
The sale is never erased: it shows who cancelled it, and why.

---

## 12. Setting up M-Pesa (Owner / Manager)

1. On the Hub server, your shop is created and given a **Shop API key** (and its Safaricom Paybill/Till credentials
   are saved encrypted on the Hub).
2. In the app, open **Shop settings**, scroll to **M-Pesa Hub**, enter the **Hub address** and **Shop API key**,
   tap **Test connection**, and tap **Save**.

---

## 12a. Reports ("View reports and metrics"; Owner and Managers)

Tap **Reports** to see how the shop is doing. Choose **Day**, **Week** (Monday to Sunday) or **Month** at the top,
and use the arrows to go back in time.

- **Summary cards**: total sales (VAT included), number of sales, average sale, and the VAT inside the total
  (with sales excluding VAT). The arrow badge (for example **↑ +12%**) compares with the period before: yesterday,
  last week or last month. Cancelled sales and sales still waiting for M-Pesa are shown on their own lines,
  **not** added in.
- **Takings over time**: a line per hour (Day) or per day (Week, Month). Hover or tap a point to see the amount.
- **Busy hours** (Week and Month): one square per weekday and hour; darker means more sales. Use it to plan
  staff and restocking. Hover or tap a square for the number.
- **Running low**: products at or below their reorder level (if you may see stock levels).
- **Gross profit**: sales excluding VAT minus what the items cost you, with the margin (%). It uses the
  **cost price** on each product, copied at the moment of each sale, so changing a cost later does not change
  old profit. Enter cost prices **without** the VAT you claim back. Items with no cost price are left out and
  the card says "covers 40 of 52 items sold". It is before rent, wages and other expenses, and is not a tax
  figure.
- **Cashiers** also show **refunds**: their sales in the period that were later cancelled.
- **By payment method**: how much came in as cash and how much by M-Pesa. Use it to check the cash drawer and
  the M-Pesa statement.
- **By cashier**: sales and takings for each person (reports show everyone, unlike the Sales screen).
- **Best sellers**: the 10 products that brought in the most money, with quantities.

A sale counts on the day it was **started**. The figures update by themselves while the screen is open.
The VAT figures help with your records but are **not** a tax return: check them with your accountant.

**Custom report:** tap **Custom report** on the Reports screen to pick any date range (or **Day**, **This week**,
**This month**, **Last 30 days**), group sales by **Product**, **Category**, **Cashier**, **Payment** or **Day**,
and tap **Copy as CSV** to paste the table into a spreadsheet.

**Trying it out (test builds only):** *Shop settings → Load demo data* adds 12 "Demo:" products, two demo
cashiers (Demo Wanjiku, PIN 4826; Demo Otieno, PIN 7319) and about 6 weeks of made-up sales, so the Reports
screen has something to show. It **cannot be removed**, so only use it on a test till. The button does not
exist in the version shops receive.

---

## 12b. Handy extras

- **Best sellers (Sell):** after a few sales, a row of your most-sold items appears under the search box.
  One tap adds the item - useful for things with no barcode.
- **Till keys (keyboard):** **F2** search, **F8** pay Cash, **F9** pay M-Pesa, **Esc** clear the search, or
  (with an empty search) clear the basket after asking.
- **Cash keypad:** on tablets and till PCs the Cash window has big number keys and quick buttons
  (Exact, then the next round notes). The scanner still types into the amount box.
- **Photos and categories (Products > a product):** *Add photo* (any picture; it is shrunk automatically)
  and *Category* (type one, or tap an existing one so spelling stays the same). Category chips then
  appear on Products, Stock levels and Sell to show just that group.
- **Today strip (home):** today's sales total (cashiers: their own sales) and how many items are low.
  Tap either to open that screen.
- **Hub dot (next to the shop name):** green = M-Pesa ready, grey = Hub offline (selling still works),
  amber = checking. No dot = no Hub set up.
- **Stock health bar (Stock levels):** red at or below the warn level, amber up to twice it, green above.
- **High contrast (account menu, top or bottom of the menu bar):** stronger text and borders for your own
  screens. It also switches on by itself if the device's own high-contrast setting is on.

## 13. Where is my data?

Everything is saved **on this device** (and M-Pesa payment requests go through your Hub).
**Uninstalling the app deletes the shop data**, so keep backups (below) somewhere else too.

## 13a. Backups and restoring ("Back up and restore data"; the owner)

- **Automatic:** the first time someone logs in each day, the till saves a backup by itself and keeps
  the last 14. **These stay on this device**: they help after a mistake, not if the computer or phone breaks
  or is lost.
- **Back up now:** *Backup → Back up now* saves one immediately (kept until you delete it).
- **Keep a copy elsewhere, at least once a week:** in the list, tap **⋮** on a backup and choose
  **Save a copy…** (for example to a USB stick) or **Share…** (Google Drive, email).
- **Restore:** tap **⋮ → Restore** on a backup in the list, or **Restore from a file…** for a copy you saved
  elsewhere. The till checks the file first and shows the shop name, how many sales it has and the date of
  the last sale. **Restoring replaces everything on this till**: sales made after that backup are gone from
  this till. A safety copy of the current data is saved first, then everyone logs in again.
- **Moving to a new computer or phone:** install Duka POS and, on the first setup screen, tap **Moving from
  another till? Restore a backup…** and choose your backup file. Then log in with your usual PIN. Enter the
  Hub address and key again in Shop settings (they are not in the backup).
- **Keep backup files private:** they hold your sales, products, prices and staff names.

---

## Glossary

- **PIN**: your secret 4–6 digit code. Never share it.
- **Permission**: one thing a person is allowed to do (for example *Make sales*).
- **Role**: a ready-made set of permissions (Cashier, Storekeeper, Manager).
