"""The public website: home, pricing, download and terms (privacy stays at /privacy).

Served by the Hub for now, so it shares the dashboard's Tailwind CSS and strict security headers.
Prices come from the plans table (set in the dashboard). Plans without a price show "coming
soon". Store and download links come from settings and show "coming soon" when unset.

Google Play: the Play build of the app must never link here (this site shows prices and the
/pay link). The app only links /privacy, which has no links to pricing or payment.
"""

import sqlite3
from collections.abc import Iterator
from typing import Annotated

from fastapi import APIRouter, Depends, Request
from fastapi.responses import HTMLResponse

from app import billing
from app.admin_web import templates
from app.config import Settings
from app.db import connect

PAGES = ("/", "/pricing", "/download", "/terms")
# Change this date whenever site/terms.html changes.
TERMS_UPDATED = "17 December 2026"


def site_router(settings: Settings, pay_ready: bool) -> APIRouter:
    router = APIRouter(include_in_schema=False)

    def db() -> Iterator[sqlite3.Connection]:
        conn = connect(settings.db_path)
        try:
            yield conn
        finally:
            conn.close()

    Db = Annotated[sqlite3.Connection, Depends(db)]

    def page(request: Request, name: str, active: str, **ctx):
        return templates.TemplateResponse(
            request,
            f"site/{name}.html",
            {
                "active": active,
                "contact": settings.privacy_contact_email,
                "play_url": settings.site_play_url,
                "windows_url": settings.site_windows_url,
                "pay_ready": pay_ready,
                **ctx,
            },
        )

    def trial(conn: sqlite3.Connection) -> dict:
        return {
            "days": billing.setting(conn, "trial_days", 30),
            "grace_days": billing.setting(conn, "grace_days", 7),
            "max_devices": billing.setting(conn, "trial_max_devices", 3),
        }

    @router.get("/", response_class=HTMLResponse)
    def home(request: Request, conn: Db):
        return page(request, "home", "home", trial=trial(conn))

    @router.get("/pricing", response_class=HTMLResponse)
    def pricing(request: Request, conn: Db):
        plans = conn.execute(
            "SELECT code, name, period, price_cents, max_devices FROM plans "
            "WHERE active = 1 ORDER BY CASE period WHEN 'month' THEN 0 ELSE 1 END, id"
        ).fetchall()
        return page(request, "pricing", "pricing", plans=plans, trial=trial(conn))

    @router.get("/download", response_class=HTMLResponse)
    def download(request: Request):
        return page(request, "download", "download")

    @router.get("/terms", response_class=HTMLResponse)
    def terms(request: Request, conn: Db):
        return page(request, "terms", "", trial=trial(conn), updated=TERMS_UPDATED)

    return router
