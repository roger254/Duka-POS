"""Create or update Duka_POS_Task_List.xlsx (task, phase, estimated h, actual h, status, notes).

Usage: tools/.venv/Scripts/python tools/make_task_list.py

This script is the source of truth while Claude maintains the tracker:
- rows are matched by (phase, task text);
- matched rows get Estimated / Actual / Status / Notes refreshed from TASKS;
- new tasks are appended; the TOTAL row is always rebuilt at the bottom.
If you start editing the spreadsheet by hand, tell Claude so this script stops overwriting it.
"""

from pathlib import Path

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Font, PatternFill
from openpyxl.worksheet.datavalidation import DataValidation

OUT = Path(__file__).resolve().parent.parent / "Duka_POS_Task_List.xlsx"
HEADERS = ["Task", "Phase", "Estimated hours", "Actual hours", "Status", "Notes"]
STATUSES = "Todo,In progress,Blocked,Done"
TOTAL = "TOTAL"

# (task, phase, estimate, actual, status, notes)
TASKS = [
    ("Confirm plan, ambiguities, accounts (step 8.1)", "0", 1, 1, "Done", ""),
    ("Move old KMP template to DukaPos_old_kmp", "0", 0.25, 0.25, "Done", "Nothing deleted"),
    ("git init, branch phase-0-foundation", "0", 0.25, 0.25, "Done", "Identity: Rogerbrian (repo-local)"),
    ("Hub stub: FastAPI /healthz + pytest + ruff", "0", 2, 1, "Done", "3 tests pass, CI on Python 3.12.16"),
    ("Hub Dockerfile, compose, Caddyfile, .env.example", "0", 2, 1, "Done", "docker build not run yet"),
    ("ci.yml / release.yml / deploy-hub.yml skeleton", "0", 4, 3, "Done",
     "ci green on GitHub; release/deploy not run yet"),
    ("Docs: Guide, Secrets, Accounts, CHANGELOG", "0", 2, 2, "Done", ""),
    ("Fix local Flutter SDK (git safe.directory) + flutter doctor", "0", 1, 0.5, "Done",
     "Fixed by user; Flutter 3.47.5. flutter doctor not run yet"),
    ("flutter create (windows, macos, android, ios), minSdk 24, iOS 13", "0", 1.5, 1, "Done",
     "iOS floor is 15.0 in Flutter 3.47"),
    ("Add Riverpod, Drift, Dio, build_runner, lints (versions from pub.dev)", "0", 1.5, 1, "Done",
     "Resolved by flutter pub add"),
    ("Hello World screen + widget test", "0", 1, 1, "Done", "3 tests pass; EN + draft SW"),
    ("Create private GitHub repo, push, green CI, PR", "0", 1, 1, "Done", "PR #1, #2 merged"),
    ("Tag v0.1.0-alpha (ask first)", "0", 0.5, 0.5, "Done", "Release run succeeded"),
    ("Phase 1: inventory, scanning, PIN login, permissions", "1", 40, None, "Done",
     "v0.2.0; tester build test-v0.2.0-b1 published"),
    ("Branch flow feature -> development -> main -> release + test-build workflow", "1", 2, 2, "Done",
     "PR #3; test-build/release not run yet"),
    ("Money / Quantity integer types + tests", "1", 3, 2, "Done", "12 tests"),
    ("Drift schema v1: tax classes, products, barcodes, append-only ledger, users, permissions", "1", 5, 4,
     "Done", "12 DB tests; tax codes VERIFY vs KRA spec"),
    ("Shop settings + bcrypt PIN auth, lockout, staff/permission service", "1", 5, 4, "Done", "16 tests"),
    ("Screens: setup wizard, login keypad, home, staff, shop settings + widget tests", "1", 8, 6, "Done",
     "48 tests total; Windows debug build OK"),
    ("User guide for shop staff (docs/User_Guide.md)", "1", 1, 2, "Done", "Phase 1 complete; grows each phase"),
    ("Products list/editor with tax classes (default B)", "1", 6, 4, "Done", "Service + widget tests"),
    ("Stock in, stock levels, low-stock list", "1", 6, 4, "Done", "History + adjustments with reason"),
    ("Barcode scanning: USB wedge + camera", "1", 5, 3, "Done",
     "Pilot: Metrologic MS9540 (USB wedge). Camera: mobile_scanner 7.5.1, no Windows; not tried on a device"),
    ("Scanner safety: PIN pad / quantity box / 100k cap", "1", 1, 1, "Done", "Tests cover all three"),
    ("Try the MS9540 on the real till (Enter suffix, keyboard layout)", "1", 0.5, None, "Blocked",
     "Deferred: scanner not with user yet; user will say when"),
    ("Camera scanning on a real phone", "1", 0.5, None, "Blocked", "Deferred until user says"),
    ("Move screen text into EN/SW translation files", "1", 2, 3, "Done",
     "+ per-user language; service error messages still EN; SW needs native review"),
    ("Local Android debug build", "1", 0.5, 0.5, "Done", "1st run failed (CMake installed mid-build); retry OK"),
    ("Phase 2: checkout, cash, delayed M-Pesa, receipts", "2", 50, None, "In progress",
     "Broken down in the rows below"),
    ("Schema v3: sales, sale lines, payments (append-only) + upgrade tests", "2", 3, 2, "Done", "v1->v3, v2->v3"),
    ("Sales service: cart, cash checkout in one transaction, cancel", "2", 5, 3, "Done", "13 tests"),
    ("Sell screen + cash payment dialog", "2", 6, 4, "Done", "Scan guard on cash box; widget tests"),
    ("Sales history by day, sale details, cancel with reason", "2", 4, 2, "Done", "87 tests total"),
    ("M-Pesa Daraja via Hub (2b)", "2", 20, None, "Todo", "Needs Safaricom accounts; warn on cost/legal first"),
    ("Receipts: print / share (2c)", "2", 8, None, "Todo", "Ask user which receipt printer"),
    ("Phase 3: KRA queue and VSCU", "3", 40, None, "Todo", "Certification needed"),
    ("Phase 4: tasks, activity log, metrics", "4", 30, None, "Todo", ""),
    ("Phase 5: customer chat", "5", 30, None, "Todo", ""),
    ("Phase 6: licensing, updates, backups, onboarding, support", "6", 50, None, "Todo", ""),
]


def new_workbook():
    wb = Workbook()
    ws = wb.active
    ws.title = "Tasks"
    ws.append(HEADERS)
    for cell in ws[1]:
        cell.font = Font(bold=True, color="FFFFFF")
        cell.fill = PatternFill("solid", fgColor="1F6F43")
    ws.freeze_panes = "A2"
    for col, width in zip("ABCDEF", (62, 8, 16, 14, 13, 45), strict=True):
        ws.column_dimensions[col].width = width
    dv = DataValidation(type="list", formula1=f'"{STATUSES}"', allow_blank=True)
    ws.add_data_validation(dv)
    dv.add("E2:E1000")
    return wb, ws


def main() -> None:
    wb, ws = (load_workbook(OUT), None) if OUT.exists() else new_workbook()
    ws = ws or wb.active

    # Drop old TOTAL row(s); rebuilt below.
    for row in range(ws.max_row, 1, -1):
        if ws.cell(row=row, column=1).value == TOTAL:
            ws.delete_rows(row)

    index = {
        (str(ws.cell(row=r, column=2).value), str(ws.cell(row=r, column=1).value)): r
        for r in range(2, ws.max_row + 1)
        if ws.cell(row=r, column=1).value
    }

    added = updated = 0
    for task, phase, est, actual, status, notes in TASKS:
        row = index.get((phase, task))
        if row is None:
            ws.append([task, phase, est, actual, status, notes])
            added += 1
        else:
            for col, value in zip((3, 4, 5, 6), (est, actual, status, notes), strict=True):
                ws.cell(row=row, column=col, value=value)
            updated += 1

    last = ws.max_row
    ws.append([TOTAL, "", f"=SUM(C2:C{last})", f"=SUM(D2:D{last})", "", ""])
    ws.cell(row=ws.max_row, column=1).font = Font(bold=True)

    wb.save(OUT)
    print(f"{OUT.name}: {added} added, {updated} updated, {ws.max_row - 2} task rows")


if __name__ == "__main__":
    main()
