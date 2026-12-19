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
from datetime import UTC, date, datetime, time, timedelta
from pathlib import Path
from typing import Annotated

from fastapi import APIRouter, Depends, Form, HTTPException, Request, Response
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from markupsafe import escape

from app import admin_auth, apppolicy, billing, logbuffer, shop_admin
from app.apppolicy import AppPolicy, AppPolicyError
from app.config import Settings
from app.db import connect
from app.keys import Vault, same
from app.ncba import amount_to_cents
from app.playstore import PlayClient, PlayError

COOKIE = "duka_admin"
# Ids of the lists that refresh themselves (logs.html, shops.html).
AUTO_REFRESH = {"log-lines", "shop-rows"}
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


def _ymd(value: str | None) -> str:
    """For <input type=date>: the Nairobi date as 2027-01-31."""
    return (billing.parse(value) + NAIROBI).date().isoformat() if value else ""


templates.env.filters.update(local=_local, day=_day, kes=_kes, ymd=_ymd)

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
    path = request.url.path
    # Dashboard, billing pages and the public website (app.site_web).
    if path.startswith(("/admin", "/pay")) or path in ("/", "/pricing", "/download", "/terms"):
        for name, value in SECURITY_HEADERS.items():
            response.headers.setdefault(name, value)
    return response


def admin_router(settings: Settings, vault: Vault | None) -> APIRouter:
    router = APIRouter(prefix="/admin", include_in_schema=False)
    logbuffer.install()
    secure_cookie = settings.public_url.startswith("https://")

    def db() -> Iterator[sqlite3.Connection]:
        conn = connect(settings.db_path)
        try:
            yield conn
        finally:
            conn.close()

    Db = Annotated[sqlite3.Connection, Depends(db)]

    def current_admin(request: Request, conn: Db) -> dict:
        # htmx names the element that asked: the self-refreshing lists don't count as activity.
        polling = request.headers.get("HX-Trigger") in AUTO_REFRESH
        admin = admin_auth.session(conn, request.cookies.get(COOKIE), touch=not polling)
        if admin is None:
            headers = {"Location": "/admin/login"}
            if request.headers.get("HX-Request"):
                headers["HX-Redirect"] = "/admin/login"
            raise HTTPException(303, "Log in first", headers=headers)
        return admin

    Admin = Annotated[dict, Depends(current_admin)]
    CsrfForm = Annotated[str, Form()]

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

    @router.post("/shops/{shop_id}/subscription", response_class=HTMLResponse)
    def set_subscription(
        request: Request,
        conn: Db,
        admin: Admin,
        shop_id: int,
        plan: Annotated[str, Form(max_length=40)],
        paid_until: Annotated[date, Form()],
        note: Annotated[str, Form(max_length=200)] = "",
        csrf: Annotated[str, Form()] = "",
    ):
        """Sets the plan (or trial) and the last paid day (to 23:59:59 Nairobi time)."""
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        end = datetime.combine(paid_until, time(23, 59, 59)) - NAIROBI
        try:
            billing.set_subscription(
                conn,
                shop_id,
                plan_code=None if plan == "trial" else plan,
                paid_until=end.replace(tzinfo=UTC),
                note=note.strip() or None,
            )
        except billing.BillingError as e:
            raise HTTPException(e.status, e.message) from e
        admin_auth.audit(
            conn,
            admin["admin_id"],
            "set_subscription",
            shop_id=shop_id,
            detail=f"{plan} until {paid_until.isoformat()} {note}".strip(),
        )
        return _subscription_card(request, conn, admin, shop_id)

    def go(request: Request, url: str) -> Response:
        if request.headers.get("HX-Request"):
            return Response(status_code=204, headers={"HX-Redirect": url})
        return RedirectResponse(url, 303)

    @router.post("/shops/{shop_id}/close")
    def close(request: Request, conn: Db, admin: Admin, shop_id: int, csrf: CsrfForm = ""):
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        revoked = shop_admin.close_shop(conn, shop_id)
        admin_auth.audit(
            conn, admin["admin_id"], "close_shop", shop_id=shop_id, detail=f"{revoked} devices"
        )
        return go(request, f"/admin/shops/{shop_id}")

    @router.post("/shops/{shop_id}/reopen")
    def reopen(request: Request, conn: Db, admin: Admin, shop_id: int, csrf: CsrfForm = ""):
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        shop_admin.reopen_shop(conn, shop_id)
        admin_auth.audit(conn, admin["admin_id"], "reopen_shop", shop_id=shop_id)
        return go(request, f"/admin/shops/{shop_id}")

    @router.post("/shops/{shop_id}/delete")
    def delete(
        request: Request,
        conn: Db,
        admin: Admin,
        shop_id: int,
        confirm: Annotated[str, Form(max_length=80)] = "",
        csrf: CsrfForm = "",
    ):
        check_csrf(request, admin, csrf)
        _shop_or_404(conn, shop_id)
        try:
            name = shop_admin.delete_shop(conn, shop_id, confirm)
        except shop_admin.ShopAdminError as e:
            # Shown under the form (htmx only swaps in 2xx answers).
            return HTMLResponse(str(escape(str(e))))
        # The audit row keeps the number and name: the shop itself is gone.
        admin_auth.audit(
            conn, admin["admin_id"], "delete_shop", shop_id=shop_id, detail=f"#{shop_id} {name}"
        )
        return go(request, "/admin/shops")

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

    # ------------------------------------------------------------ payments, logs

    @router.get("/payments", response_class=HTMLResponse)
    def payments(request: Request, conn: Db, admin: Admin, source: str = ""):
        where, args = ("WHERE p.source = ?", (source,)) if source in billing.SOURCES else ("", ())
        rows = conn.execute(
            f"""SELECT p.*, s.name AS shop_name, pl.name AS plan_name
                FROM subscription_payments p JOIN shops s ON s.id = p.shop_id
                LEFT JOIN plans pl ON pl.id = p.plan_id {where}
                ORDER BY p.id DESC LIMIT 500""",  # noqa: S608 - `where` is one of two constants
            args,
        ).fetchall()
        total = sum(r["amount_cents"] for r in rows if r["source"] != "admin")
        return page(
            request,
            "admin/payments.html",
            admin,
            payments=rows,
            total=total,
            source=source,
            sources=billing.SOURCES,
        )

    @router.get("/logs", response_class=HTMLResponse)
    def logs(request: Request, conn: Db, admin: Admin, level: str = "", q: str = ""):
        audit = conn.execute(
            """SELECT a.*, ad.email, s.name AS shop_name FROM admin_audit a
               LEFT JOIN admins ad ON ad.id = a.admin_id LEFT JOIN shops s ON s.id = a.shop_id
               ORDER BY a.id DESC LIMIT 100"""
        ).fetchall()
        lines = logbuffer.BUFFER.recent(level=level, text=q)
        name = "admin/_log_lines.html" if request.headers.get("HX-Request") else "admin/logs.html"
        return page(request, name, admin, lines=lines, audit=audit, level=level, q=q)

    # ------------------------------------------------------------ settings

    def _settings_page(request, conn, admin, status_code: int = 200, **extra):
        plans = conn.execute("SELECT * FROM plans ORDER BY period, id").fetchall()
        values = {k: billing.setting(conn, k, d) for k, d in billing.SETTINGS.items()}
        # Every app version a device has reported, so the admin can pick one to enforce
        # rather than typing it in. Newest first (numeric, not string: 0.2.10 > 0.2.3).
        seen = [
            r[0]
            for r in conn.execute(
                "SELECT DISTINCT app_version FROM devices WHERE app_version IS NOT NULL "
                "AND app_version != ''"
            ).fetchall()
        ]
        seen.sort(key=lambda v: (apppolicy.parse_version(v) or (0,), v), reverse=True)
        policy = AppPolicy(conn).get()
        return page(
            request,
            "admin/settings.html",
            admin,
            status_code,
            plans=plans,
            settings=values,
            app_policy=policy,
            app_versions=seen,
            play_latest=policy.get("play_latest", ""),
            **extra,
        )

    @router.post("/settings/play-refresh", response_class=HTMLResponse)
    def refresh_from_play(
        request: Request, conn: Db, admin: Admin, csrf: Annotated[str, Form()] = ""
    ):
        """Asks Play what is published and stores it, so the admin can pick it."""
        check_csrf(request, admin, csrf)
        if not settings.play_service_account_file:
            return _settings_page(
                request,
                conn,
                admin,
                200,
                play_error="Set HUB_PLAY_SERVICE_ACCOUNT_FILE to enable this.",
            )
        try:
            client = PlayClient.from_file(
                settings.play_package_name, settings.play_service_account_file
            )
            latest = client.latest_version()
        except PlayError as e:
            admin_auth.audit(conn, admin["admin_id"], "play_refresh_failed", detail=e.message)
            return _settings_page(request, conn, admin, 200, play_error=e.message)
        except Exception as e:  # httpx errors, bad JSON: still show it, don't 500 the page
            admin_auth.audit(conn, admin["admin_id"], "play_refresh_failed", detail=str(e))
            return _settings_page(request, conn, admin, 200, play_error=f"Could not read Play: {e}")
        AppPolicy(conn).set_play_latest(latest)
        admin_auth.audit(conn, admin["admin_id"], "play_refresh", detail=f"latest={latest}")
        note = (
            f"Play says the latest version is {latest}." if latest else "Play returned no versions."
        )
        return _settings_page(request, conn, admin, saved=note)

    @router.get("/settings", response_class=HTMLResponse)
    def settings_page(request: Request, conn: Db, admin: Admin):
        return _settings_page(request, conn, admin)

    @router.post("/settings/billing", response_class=HTMLResponse)
    def save_billing(
        request: Request,
        conn: Db,
        admin: Admin,
        trial_days: Annotated[int, Form(ge=0, le=365)],
        grace_days: Annotated[int, Form(ge=0, le=60)],
        trial_max_devices: Annotated[int, Form(ge=1, le=50)],
        trial_max_products: Annotated[int, Form(ge=1, le=100000)],
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, admin, csrf)
        values = {
            "trial_days": trial_days,
            "grace_days": grace_days,
            "trial_max_devices": trial_max_devices,
            "trial_max_products": trial_max_products,
        }
        for key, value in values.items():
            billing.set_setting(conn, key, value)
        detail = ", ".join(f"{k}={v}" for k, v in values.items())
        admin_auth.audit(conn, admin["admin_id"], "billing_settings", detail=detail)
        return _settings_page(request, conn, admin, saved="Trial and grace settings saved.")

    @router.post("/settings/app-policy", response_class=HTMLResponse)
    def save_app_policy(
        request: Request,
        conn: Db,
        admin: Admin,
        mode: Annotated[str, Form(max_length=10)],
        min_version: Annotated[str, Form(max_length=40)] = "",
        notes: Annotated[str, Form(max_length=2000)] = "",
        download_url: Annotated[str, Form(max_length=300)] = "",
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, admin, csrf)
        try:
            policy = AppPolicy(conn).set(
                mode=mode, min_version=min_version, notes=notes, download_url=download_url
            )
        except AppPolicyError as e:
            admin_auth.audit(conn, admin["admin_id"], "app_policy_failed", detail=e.message)
            return _settings_page(request, conn, admin, 400, error=e.message)
        admin_auth.audit(
            conn,
            admin["admin_id"],
            "app_policy",
            detail=f"mode={policy['mode']} min={policy['min_version']}",
        )
        return _settings_page(request, conn, admin, saved="Update policy saved.")

    @router.post("/settings/plans/{plan_id}", response_class=HTMLResponse)
    def save_plan(
        request: Request,
        conn: Db,
        admin: Admin,
        plan_id: int,
        name: Annotated[str, Form(min_length=1, max_length=60)],
        max_devices: Annotated[int, Form(ge=1, le=100)],
        price: Annotated[str, Form(max_length=20)] = "",
        play_product_id: Annotated[str, Form(max_length=100)] = "",
        active: Annotated[str, Form()] = "",
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, admin, csrf)
        if conn.execute("SELECT 1 FROM plans WHERE id = ?", (plan_id,)).fetchone() is None:
            raise HTTPException(404, "Plan not found")
        price_cents = None
        if price.strip():
            price_cents = amount_to_cents(price.replace(",", ""))
            if price_cents is None:
                return _settings_page(
                    request, conn, admin, 400, error="Price must be a positive amount, e.g. 1500."
                )
        conn.execute(
            """UPDATE plans SET name = ?, price_cents = ?, max_devices = ?, play_product_id = ?,
                   active = ?, updated_at = ? WHERE id = ?""",
            (
                name.strip(),
                price_cents,
                max_devices,
                play_product_id.strip() or None,
                1 if active else 0,
                billing.iso(billing.now_utc()),
                plan_id,
            ),
        )
        admin_auth.audit(
            conn,
            admin["admin_id"],
            "plan",
            detail=f"{name.strip()}: {_kes(price_cents)}, {max_devices} devices, "
            f"{'active' if active else 'hidden'}",
        )
        return _settings_page(request, conn, admin, saved=f"Plan {name.strip()} saved.")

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
                "active": bool(r["active"]),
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
        """SELECT name, device_type, created_at, last_seen_at, revoked_at, app_version FROM devices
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
        "money_records": shop_admin.money_records(conn, shop_id),
        "plans": conn.execute("SELECT code, name FROM plans ORDER BY period, id").fetchall(),
        "rejected": conn.execute(
            "SELECT reason, COUNT(*) AS n FROM sync_rejections WHERE shop_id = ? GROUP BY reason",
            (shop_id,),
        ).fetchall(),
    }
