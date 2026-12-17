"""The billing website: owners pay their Duka POS subscription by M-Pesa at /pay.

Sign-in is a code sent to the shop's owner email (app.owner_auth). Pages are server-rendered
(Jinja2 + HTMX + the dashboard's Tailwind CSS) with the same strict security headers as /admin.
Every POST carries the session's CSRF token. The Play build of the app never links here.
"""

import sqlite3
from collections.abc import Callable, Iterator
from typing import Annotated

from fastapi import APIRouter, Depends, Form, HTTPException, Request
from fastapi.responses import HTMLResponse, RedirectResponse

from app import billing, consolidation, owner_auth
from app.admin_web import templates
from app.config import Settings
from app.db import connect
from app.keys import same
from app.mailer import Mailer
from app.payments import PaymentError
from app.signup import SignupError
from app.subscription_pay import SubscriptionPay, payable_plans

COOKIE = "duka_owner"


def owner_router(
    settings: Settings,
    mailer: Mailer | None,
    make_pay: Callable[[sqlite3.Connection], SubscriptionPay],
    mpesa_ready: bool,
) -> APIRouter:
    router = APIRouter(prefix="/pay", include_in_schema=False)
    secure_cookie = settings.public_url.startswith("https://")

    def db() -> Iterator[sqlite3.Connection]:
        conn = connect(settings.db_path)
        try:
            yield conn
        finally:
            conn.close()

    Db = Annotated[sqlite3.Connection, Depends(db)]

    def current_owner(request: Request, conn: Db) -> dict:
        # The payment status poll doesn't count as activity.
        polling = (request.headers.get("HX-Trigger") or "").startswith("pay-status")
        owner = owner_auth.session(conn, request.cookies.get(COOKIE), touch=not polling)
        if owner is None:
            headers = {"Location": "/pay"}
            if request.headers.get("HX-Request"):
                headers["HX-Redirect"] = "/pay"
            raise HTTPException(303, "Sign in first", headers=headers)
        return owner

    Owner = Annotated[dict, Depends(current_owner)]

    def check_csrf(request: Request, owner: dict, form_value: str | None) -> None:
        sent = request.headers.get("X-CSRF-Token") or form_value or ""
        if not same(sent, owner["csrf"]):
            raise HTTPException(403, "Session check failed. Reload the page.")

    def own_shop(conn: sqlite3.Connection, owner: dict, shop_id: int) -> sqlite3.Row:
        for shop in owner_auth.shops_for(conn, owner["email"]):
            if shop["id"] == shop_id:
                return shop
        raise HTTPException(404, "No such shop")

    def page(request: Request, name: str, owner: dict | None, status_code: int = 200, **ctx):
        return templates.TemplateResponse(
            request, name, {"owner": owner, **ctx}, status_code=status_code
        )

    # ------------------------------------------------------------ sign in / out

    @router.get("", response_class=HTMLResponse)
    def start(request: Request, conn: Db):
        if owner_auth.session(conn, request.cookies.get(COOKIE)):
            return RedirectResponse("/pay/shops", 303)
        return page(request, "pay/login.html", None)

    @router.post("/code", response_class=HTMLResponse)
    def send_code(request: Request, conn: Db, email: Annotated[str, Form(max_length=254)] = ""):
        try:
            if mailer is None:
                raise SignupError("Signing in by email isn't set up on this Hub yet.", 503)
            clean = owner_auth.start_login(conn, mailer, email)
        except SignupError as e:
            return page(request, "pay/login.html", None, e.status, error=e.message, email=email)
        return page(request, "pay/login.html", None, sent=True, email=clean)

    @router.post("/login", response_class=HTMLResponse)
    def login(
        request: Request,
        conn: Db,
        email: Annotated[str, Form(max_length=254)] = "",
        code: Annotated[str, Form(max_length=12)] = "",
    ):
        try:
            token, _ = owner_auth.verify_login(conn, email, code)
        except SignupError as e:
            ctx = {"error": e.message, "email": email, "sent": True}
            return page(request, "pay/login.html", None, e.status, **ctx)
        response = RedirectResponse("/pay/shops", 303)
        response.set_cookie(
            COOKIE,
            token,
            max_age=int(owner_auth.MAX_SESSION.total_seconds()),
            path="/pay",
            secure=secure_cookie,
            httponly=True,
            samesite="strict",
        )
        return response

    @router.post("/logout")
    def logout(request: Request, conn: Db, owner: Owner, csrf: Annotated[str, Form()] = ""):
        check_csrf(request, owner, csrf)
        owner_auth.logout(conn, request.cookies.get(COOKIE))
        response = RedirectResponse("/pay", 303)
        response.delete_cookie(COOKIE, path="/pay")
        return response

    # ------------------------------------------------------------ pay

    @router.get("/shops", response_class=HTMLResponse)
    def shops(request: Request, conn: Db, owner: Owner):
        rows = [
            {
                "id": s["id"],
                "name": s["name"],
                "sub": billing.status(conn, s["id"]),
                "offline": consolidation.count_pending(conn, s["id"]),
            }
            for s in owner_auth.shops_for(conn, owner["email"])
        ]
        plans = payable_plans(conn) if mpesa_ready else []
        return page(request, "pay/shops.html", owner, shops=rows, plans=plans)

    @router.post("/shops/{shop_id}/stk", response_class=HTMLResponse)
    def pay(
        request: Request,
        shop_id: int,
        conn: Db,
        owner: Owner,
        plan: Annotated[str, Form(max_length=40)] = "",
        phone: Annotated[str, Form(max_length=16)] = "",
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, owner, csrf)
        own_shop(conn, owner, shop_id)
        try:
            payment = make_pay(conn).start(shop_id, plan_code=plan, phone=phone)
        except PaymentError as e:
            # htmx doesn't swap 4xx answers, so errors come back as a 200 fragment.
            return page(request, "pay/_payment.html", owner, shop_id=shop_id, error=e.message)
        return page(request, "pay/_payment.html", owner, shop_id=shop_id, payment=payment)

    @router.get("/shops/{shop_id}/stk/{request_id}", response_class=HTMLResponse)
    def payment_status(request: Request, shop_id: int, request_id: int, conn: Db, owner: Owner):
        own_shop(conn, owner, shop_id)
        try:
            payment = make_pay(conn).status(shop_id, request_id)
        except PaymentError as e:
            return page(request, "pay/_payment.html", owner, shop_id=shop_id, error=e.message)
        sub = billing.status(conn, shop_id) if payment["extended"] else None
        return page(request, "pay/_payment.html", owner, shop_id=shop_id, payment=payment, sub=sub)

    # ------------------------------------------------------------ offline sales

    @router.get("/shops/{shop_id}/offline", response_class=HTMLResponse)
    def offline_sales(request: Request, shop_id: int, conn: Db, owner: Owner):
        """Sales a till made offline, for the owner to check (docs/Hub_Required_Plan.md, C)."""
        shop = own_shop(conn, owner, shop_id)
        sales = consolidation.pending(conn, shop_id)
        return page(request, "pay/offline.html", owner, shop=shop, sales=sales)

    @router.post("/shops/{shop_id}/offline/accept")
    def accept_offline(
        request: Request,
        shop_id: int,
        conn: Db,
        owner: Owner,
        sale_uuid: Annotated[str, Form(max_length=40)] = "",
        all: Annotated[bool, Form()] = False,  # noqa: A002 - the form field's name
        csrf: Annotated[str, Form()] = "",
    ):
        check_csrf(request, owner, csrf)
        own_shop(conn, owner, shop_id)
        if all:
            consolidation.accept(conn, shop_id, None)
        elif sale_uuid:
            consolidation.accept(conn, shop_id, [sale_uuid])
        return RedirectResponse(f"/pay/shops/{shop_id}/offline", 303)

    return router
