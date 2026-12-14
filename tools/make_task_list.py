"""Create or extend Duka_POS_Task_List.xlsx (task, phase, estimated h, actual h, status).

Usage: tools/.venv/Scripts/python tools/make_task_list.py
If the file exists, tasks already present (same phase + task text) are kept with whatever
actual hours / status you typed in Excel; only new tasks are appended.
"""

from pathlib import Path

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Font, PatternFill
from openpyxl.worksheet.datavalidation import DataValidation

OUT = Path(__file__).resolve().parent.parent / "Duka_POS_Task_List.xlsx"
HEADERS = ["Task", "Phase", "Estimated hours", "Actual hours", "Status", "Notes"]
STATUSES = "Todo,In progress,Blocked,Done"

# (task, phase, estimate, actual, status, notes)
TASKS = [
    ("Confirm plan, ambiguities, accounts (step 8.1)", "0", 1, 1, "Done", ""),
    ("Move old KMP template to DukaPos_old_kmp", "0", 0.25, 0.25, "Done", "Nothing deleted"),
    ("git init, branch phase-0-foundation", "0", 0.25, 0.25, "Done", "No commits yet"),
    ("Hub stub: FastAPI /healthz + pytest + ruff", "0", 2, 1, "Done", "3 tests pass locally (Py 3.15)"),
    ("Hub Dockerfile, compose, Caddyfile, .env.example", "0", 2, 1, "Done", "docker build not run yet"),
    ("ci.yml / release.yml / deploy-hub.yml skeleton", "0", 4, 2, "Done", "Not run on GitHub yet"),
    ("Docs: Guide, Secrets, Accounts, CHANGELOG", "0", 2, 1.5, "Done", ""),
    ("Fix local Flutter SDK (git safe.directory) + flutter doctor", "0", 1, None, "Blocked", "Needs user"),
    ("flutter create (windows, macos, android, ios), minSdk 24, iOS 13", "0", 1.5, None, "Todo", ""),
    ("Add Riverpod, Drift, Dio, build_runner, lints (versions from pub.dev)", "0", 1.5, None, "Todo", ""),
    ("Hello World screen + widget test", "0", 1, None, "Todo", ""),
    ("Create private GitHub repo, push, green CI, PR", "0", 1, None, "Todo", "Needs user: repo + gh/login"),
    ("Tag v0.1.0-alpha (ask first)", "0", 0.5, None, "Todo", ""),
    ("Phase 1: inventory, scanning, PIN login, permissions", "1", 40, None, "Todo", "Break down at phase start"),
    ("Phase 2: checkout, cash, delayed M-Pesa, receipts", "2", 50, None, "Todo", ""),
    ("Phase 3: KRA queue and VSCU", "3", 40, None, "Todo", "Certification needed"),
    ("Phase 4: tasks, activity log, metrics", "4", 30, None, "Todo", ""),
    ("Phase 5: customer chat", "5", 30, None, "Todo", ""),
    ("Phase 6: licensing, updates, backups, onboarding, support", "6", 50, None, "Todo", ""),
]


def main() -> None:
    if OUT.exists():
        wb = load_workbook(OUT)
        ws = wb.active
        existing = {(str(r[1]), str(r[0])) for r in ws.iter_rows(min_row=2, values_only=True) if r[0]}
    else:
        wb = Workbook()
        ws = wb.active
        ws.title = "Tasks"
        ws.append(HEADERS)
        for cell in ws[1]:
            cell.font = Font(bold=True, color="FFFFFF")
            cell.fill = PatternFill("solid", fgColor="1F6F43")
        ws.freeze_panes = "A2"
        for col, width in zip("ABCDEF", (62, 8, 16, 14, 13, 40), strict=True):
            ws.column_dimensions[col].width = width
        dv = DataValidation(type="list", formula1=f'"{STATUSES}"', allow_blank=True)
        ws.add_data_validation(dv)
        dv.add("E2:E1000")
        existing = set()

    added = 0
    for task in TASKS:
        if (task[1], task[0]) not in existing:
            ws.append(list(task))
            added += 1

    last = ws.max_row
    totals_label = "TOTAL"
    if ws.cell(row=last, column=1).value != totals_label:
        ws.append([totals_label, "", f"=SUM(C2:C{last})", f"=SUM(D2:D{last})", "", ""])
        ws.cell(row=ws.max_row, column=1).font = Font(bold=True)

    wb.save(OUT)
    print(f"{OUT.name}: {added} task(s) added, {ws.max_row - 1} data rows")


if __name__ == "__main__":
    main()
