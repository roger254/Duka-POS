"""The Duka POS admin dashboard: server-rendered pages under /admin (Jinja2 + HTMX + Tailwind).

Security:
- Every page except /admin/login needs a session (admin_auth). No session -> login page.
- Every POST must carry the session's CSRF token (form field `csrf` or header X-CSRF-Token;
  HTMX sends the header, set once on <body>). The cookie is also SameSite=Strict.
- Responses under /admin get strict security headers (see `security_headers`): no inline
  scripts or styles, no framing, nothing cached.
- Every change is written to admin_audit.
"""

import sqlite3
from collections.abc import Iterator
from datetime import UTC, timedelta
from pathlib import Path
from typing import Annotated

from fastapi import APIRouter, Depends, Form, HTTPException, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.templating import Jinja2Templates

from app import admin_auth, billing
from app.config import Settings
from app.db import connect
from app.keys import Vault, same

COOKIE = "duka_admin"
STATUSES = ("trial", "active", "grace", "expired", "suspended", "not started")
NAIROBI = timedelta(hours=3)  # East Africa Time, no daylight saving

templates = Jinja2Templates(directory=str(Path(__file__).parent / "templates"))


def _local(value: str | None) -> str:
    """'2027-01-31T09:00:00Z' -> '31 Jan 2027, 12:00' (Nairobi time)."""
    if not value:
        return "-"
    return (billing.parse(value) + NAIROBI).strftime("%d %b %Y, %H:%M")


def _day(value: str | None) -> str:
    return (billing.parse(value) + NAIROBI).strftime("%d %b %Y") if value else "-"


def _kes(cents: int | None) -> str:
    return "-" if cents is None else f"KES {cents / 100:,.2f}"


templates.env.filters.update(local=_local, day=_day, kes=_kes)

SECURITY_HEADERS = {
    "Content-Security-Policy": (
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
        "frame-ancestors 'none'; form-action 'self'; base-uri 'none'"
    ),
    "X-Frame-Options": "DENY",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Cache-Control": "no-store",
}


async def security_headers(request: Request, call_next):
    response = await call_next(request)
    if request.url.path.startswith("/admin"):
        for name, value in SECURITY_HEADERS.items():
            response.headers.setdefault(name, value)
    return response


def admin_router(settings: Settings, vault: Vault | None) -> APIRouter:
    router = APIRouter(prefix="/admin", include_in_schema=False)
    secure_cookie = settings.public_url.startswith("https://")

    def db() -> Iterator[sqlite3.Connection]:
        conn = connect(settings.db_path)
        try:
            yield conn
        finally:
            conn.close()

    Db = Annotated[sqlite3.Connection, Depends(db)]

    def current_admin(request: Request, conn: Db) -> dict:
        admin = admin_auth.session(conn, request.cookies.get(COOKIE))
        if admin is None:
            headers = {"Location": "/admin/login"}
            if request.headers.get("HX-Request"):
                headers["HX-Redirect"] = "/admin/login"
            raise HTTPException(303, "Log in first", headers=headers)
        return admin

    Admin = Annotated[dict, Depends(current_admin)]

    def check_csrf(request: Request, admin: dict, form_value: str | None) -> None:
        sent = request.headers.get("X-CSRF-Token") or form_value or ""
        if not same(sent, admin["csrf"]):
            raise HTTPException(403, "Session check failed. Reload the page.")

    def page(request: Request, name: str, admin: dict | None, status_code: int = 200, **ctx):
        return templates.TemplateResponse(
            request,
            name,
            {"admin": admin, "path": request.url.path, **ctx},
            status_code=status_code,
        )

    # ------------------------------------------------------------ login / logout

    @router.get("/login", response_class=HTMLResponse)
    def login_page(request: Request, conn: Db):
        if admin_auth.session(conn, request.cookies.get(COOKIE)):
            return RedirectResponse("/admin", 303)
        return page(request, "admin/login.html", None)

    @router.post("/login", response_class=HTMLResponse)
    def login(
        request: Request,
        conn: Db,
        email: Annotated[str, Form(max_length=254)] = "",
        password: Annotated[str, Form(max_length=200)] = "",
        code: Annotated[str, Form(max_length=12)] = "",
    ):
        if vault is None:
            return page(request, "admin/login.html", None, 503, error="Hub encryption key not set.")
        try:
            token, _ = admin_auth.login(conn, vault, email, password, code)
        except admin_auth.AdminAuthError as e:
            return page(request, "admin/login.html", None, e.status, error=e.message, email=email)
        response = RedirectResponse("/admin", 303)
        response.set_cookie(
            COOKIE,
            token,
            max_age=int(admin_auth.MAX_SESSION.total_seconds()),
            path="/admin",
            secure=secure_cookie,
            httponly=True,
            samesite="strict",
        )
        return response

    @router.post("/logout")
    def logout(request: Request, conn: Db, admin: Admin, csrf: Annotated[str, Form()] = ""):
        check_csrf(request, admin, csrf)
        admin_auth.logout(conn, request.cookies.get(COOKIE))
        response = RedirectResponse("/admin/login", 303)
        response.delete_cookie(COOKIE, path="/admin")
        return response

    # ------------------------------------------------------------ pages

    @router.get("", response_class=HTMLResponse)
    def overview(request: Request, conn: Db, admin: Admin):
        now = billing.now_utc()
        shops = _shop_rows(conn, now)
        counts = {s: 0 for s in STATUSES}
        for s in shops:
            counts[s["status"]] += 1
        soon = iso_in(now, 7)
        due_soon = [
            s
            for s in shops
            if s["status"] in ("trial", "active") and s["paid_until"] and s["paid_until"] <= soon
        ]
        month_start = now.replace(day=1, hour=0, minute=0, second=0).astimezone(UTC)
        income = conn.execute(
            """SELECT COALESCE(SUM(amount_cents), 0) FROM subscription_payments
               WHERE source != 'admin' AND created_at >= ?""",
            (billing.iso(month_start),),
        ).fetchone()[0]
        payments = conn.execute(
            """SELECT p.*, s.name AS shop_name FROM subscription_payments p
               JOIN shops s ON s.id = p.shop_id ORDER BY p.id DESC LIMIT 8"""
        ).fetchall()
        return page(
            request,
            "admin/overview.html",
            admin,
            counts=counts,
            total=len(shops),
            due_soon=sorted(due_soon, key=lambda s: s["paid_until"]),
            grace=[s for s in shops if s["status"] == "grace"],
            income=income,
            payments=payments,
            newest=sorted(shops, key=lambda s: s["created_at"], reverse=True)[:5],
        )

    @router.get("/shops", response_class=HTMLResponse)
    def shops(request: Request, conn: Db, admin: Admin, q: str = "", status: str = ""):
        rows = _shop_rows(conn, billing.now_utc())
        if q.strip():
            needle = q.strip().lower()
            rows = [r for r in rows if needle in r["name"].lower() or needle == str(r["id"])]
        if status in STATUSES:
            rows = [r for r in rows if r["status"] == status]
        name = "admin/_shop_rows.html" if request.headers.get("HX-Request") else "admin/shops.html"
        return page(request, name, admin, shops=rows, q=q, status=status, statuses=STATUSES)

    @router.get("/shops/{shop_id}", response_class=HTMLResponse)
    def shop(request: Request, conn: Db, admin: Admin, shop_id: int):
        return page(request, "admin/shop.html", admin, **_shop_detail(conn, shop_id))

    # ------------------------------------------------------------ actions (HTMX)

    def _subscription_card(request: Request, conn: sqlite3.Connection, admin: dict, shop_id: int):
        detail = _shop_detail(conn, shop_id)
        return page(request, "admin/_subscription.html", admin, **detail)

    @router.post("/shops/{shop_id}/extend", response_class=HTMLResponse)
    def extend(
        request: Request,
        conn: Db,
        admin: Admin,
        shop_id: int,
        days: Annotated[int, Form(ge=1, le=366)],
        note: Annotated[str, Form(max_length=200)] = "",
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        billing.extend(
            conn,
            shop_id,
            source="admin",
            reference=billing.admin_reference(),
            days=days,
            note=note.strip() or None,
        )
        admin_auth.audit(
            conn, admin["admin_id"], "extend", shop_id=shop_id, detail=f"{days} days {note}".strip()
        )
        return _subscription_card(request, conn, admin, shop_id)

    @router.post("/shops/{shop_id}/{action}", response_class=HTMLResponse)
    def suspend_or_resume(
        request: Request,
        conn: Db,
        admin: Admin,
        shop_id: int,
        action: str,
        csrf: Annotated[str, Form()] = "",
    ):
        if action not in ("suspend", "resume"):
            raise HTTPException(404)
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        billing.set_suspended(conn, shop_id, action == "suspend")
        admin_auth.audit(conn, admin["admin_id"], action, shop_id=shop_id)
        return _subscription_card(request, conn, admin, shop_id)

    return router


def iso_in(now, days: int) -> str:
    return billing.iso(now + timedelta(days=days))


def _shop_or_404(conn: sqlite3.Connection, shop_id: int) -> sqlite3.Row:
    row = conn.execute("SELECT * FROM shops WHERE id = ?", (shop_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "Shop not found")
    return row


def _shop_rows(conn: sqlite3.Connection, now) -> list[dict]:
    """Every shop with its status, devices and last activity. Never starts a trial."""
    grace_days = billing.setting(conn, "grace_days", 7)
    trial_max = billing.setting(conn, "trial_max_devices", 3)
    rows = conn.execute(
        """SELECT sh.id, sh.name, sh.active, sh.created_at,
                  s.shop_id, s.paid_until, s.on_trial, s.suspended,
                  p.code AS plan_code, p.max_devices AS plan_max_devices,
                  (SELECT COUNT(*) FROM devices d
                    WHERE d.shop_id = sh.id AND d.revoked_at IS NULL) AS devices,
                  (SELECT MAX(d.last_seen_at) FROM devices d WHERE d.shop_id = sh.id) AS last_seen
           FROM shops sh
           LEFT JOIN subscriptions s ON s.shop_id = sh.id
           LEFT JOIN plans p ON p.id = s.plan_id
           ORDER BY sh.id"""
    ).fetchall()
    out = []
    for r in rows:
        if r["shop_id"] is None:
            state = {"status": "not started", "plan": None, "paid_until": None, "max_devices": None}
        else:
            state = billing.describe(r, now, grace_days=grace_days, trial_max_devices=trial_max)
        out.append(
            {
                "id": r["id"],
                "name": r["name"],
                "created_at": r["created_at"],
                "devices": r["devices"],
                "last_seen": r["last_seen"],
                **{k: state[k] for k in ("status", "plan", "paid_until", "max_devices")},
                "grace_until": state.get("grace_until"),
            }
        )
    return out


def _shop_detail(conn: sqlite3.Connection, shop_id: int) -> dict:
    shop = _shop_or_404(conn, shop_id)
    [summary] = [s for s in _shop_rows(conn, billing.now_utc()) if s["id"] == shop_id]
    devices = conn.execute(
        """SELECT name, device_type, created_at, last_seen_at, revoked_at FROM devices
           WHERE shop_id = ? ORDER BY revoked_at IS NOT NULL, last_seen_at DESC""",
        (shop_id,),
    ).fetchall()
    payments = conn.execute(
        """SELECT p.*, pl.name AS plan_name FROM subscription_payments p
           LEFT JOIN plans pl ON pl.id = p.plan_id WHERE p.shop_id = ? ORDER BY p.id DESC""",
        (shop_id,),
    ).fetchall()
    audit = conn.execute(
        """SELECT a.*, ad.email FROM admin_audit a LEFT JOIN admins ad ON ad.id = a.admin_id
           WHERE a.shop_id = ? ORDER BY a.id DESC LIMIT 20""",
        (shop_id,),
    ).fetchall()
    synced = conn.execute(
        "SELECT COUNT(*), MAX(received_at) FROM sync_records WHERE shop_id = ?", (shop_id,)
    ).fetchone()
    return {
        "shop": shop,
        "summary": summary,
        "devices": devices,
        "payments": payments,
        "audit": audit,
        "synced_count": synced[0],
        "synced_last": synced[1],
    }
