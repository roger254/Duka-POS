"""Entry point of the Duka POS Hub (FastAPI).

Public (no API key): GET /healthz, GET /privacy, POST /v1/signup (only when HUB_OPEN_SIGNUP=1),
POST /v1/signup/start and /v1/signup/verify (only when HUB_EMAIL_SIGNUP=1),
and the payment callbacks Safaricom and NCBA call
(protected by a long secret in its URL instead). Everything else needs the shop's
API key in the `X-Api-Key` header.
"""

import asyncio
import html
import logging
import re
import sqlite3
from collections.abc import Iterator
from contextlib import asynccontextmanager, suppress
from datetime import timedelta
from pathlib import Path
from string import Template
from typing import Annotated

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from app import (
    admin_web,
    billing,
    consolidation,
    mailer,
    owner_web,
    push,
    reminders,
    signup,
    site_web,
)
from app.apppolicy import AppPolicy, AppPolicyError
from app.config import Settings, load_settings
from app.daraja import DarajaClient
from app.db import connect, migrate
from app.devices import DeviceError, Devices
from app.keys import Vault, token_hash
from app.ncba import IPN_PATH, NcbaIpn
from app.payments import CALLBACK_PATH, PaymentError, Payments
from app.shifts import ShiftError, Shifts
from app.subscription_pay import (
    BILLING_CALLBACK_PATH,
    SubscriptionPay,
    account_from_settings,
    payable_plans,
)
from app.sync import MAX_PULL, Sync, SyncError
from app.sync import Limits as SyncLimits

# The payment callback paths carry a secret: Safaricom's, NCBA's and our own billing one.
_SECRET_IN_PATH = re.compile(
    "("
    + "|".join(re.escape(p) for p in (CALLBACK_PATH, IPN_PATH, BILLING_CALLBACK_PATH))
    + r")/[^/?\s\"]+"
)


class HideCallbackSecret(logging.Filter):
    """Masks the secret in callback URLs before uvicorn writes its access log.

    Without this every Safaricom callback would print the shop's secret, and anyone
    who can read the logs could send fake "paid" callbacks.
    """

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.args, tuple):
            record.args = tuple(
                _SECRET_IN_PATH.sub(r"\1/***", a) if isinstance(a, str) else a for a in record.args
            )
        record.msg = _SECRET_IN_PATH.sub(r"\1/***", str(record.msg))
        return True


def _hide_secrets_in_access_log() -> None:
    access = logging.getLogger("uvicorn.access")
    if not any(isinstance(f, HideCallbackSecret) for f in access.filters):
        access.addFilter(HideCallbackSecret())


class _HubLogHandler(logging.StreamHandler):
    """Marks the handler we add, so create_app() never adds a second one."""


def _show_hub_logs() -> None:
    """Our own INFO lines (e.g. "push: Firebase Cloud Messaging on") in `docker compose logs`.

    Uvicorn only sets up its own loggers, and Python drops INFO from the rest, so without this
    a working setup was silent and only failures showed.
    """
    hub = logging.getLogger("duka_hub")
    hub.setLevel(logging.INFO)
    if not any(isinstance(h, _HubLogHandler) for h in hub.handlers):
        handler = _HubLogHandler()
        handler.setFormatter(logging.Formatter("%(levelname)s:     %(name)s: %(message)s"))
        hub.addHandler(handler)


# Change this date whenever privacy.html changes.
PRIVACY_UPDATED = "17 December 2026"


def _privacy_page(contact_email: str) -> str:
    """The policy page with the contact line filled in (escaped: it comes from .env)."""
    if contact_email:
        e = html.escape(contact_email, quote=True)
        contact = f'Email <a href="mailto:{e}">{e}</a>.'
    else:
        contact = "Use the contact details on the Duka POS listing in Google Play."
    page = Template((Path(__file__).parent / "privacy.html").read_text(encoding="utf-8"))
    return page.safe_substitute(contact=contact, updated=PRIVACY_UPDATED)


class SubscriptionPayIn(BaseModel):
    plan: str = Field(min_length=1, max_length=40)
    phone: str = Field(min_length=9, max_length=16)


class StkPushIn(BaseModel):
    sale_ref: str = Field(min_length=1, max_length=64)
    amount: int = Field(gt=0, description="Whole shillings")
    phone: str = Field(min_length=9, max_length=16)


class InviteIn(BaseModel):
    staff_name: str = Field(min_length=1, max_length=60)
    device_type: str = Field(pattern="^(till|phone)$")
    local_user_id: int | None = None
    ttl_minutes: int = Field(default=15, ge=1, le=60)


class RedeemInviteIn(BaseModel):
    code: str = Field(min_length=6, max_length=6)
    device_name: str = Field(min_length=1, max_length=60)


class SelfRegisterIn(BaseModel):
    device_name: str = Field(min_length=1, max_length=60)


class ShiftRequestIn(BaseModel):
    user_uuid: str = Field(min_length=36, max_length=36)


class ShiftDecisionIn(BaseModel):
    decision: str = Field(pattern="^(approve|decline|revoke)$")
    approver_uuid: str = Field(min_length=36, max_length=36)


class DeviceShiftDecisionIn(ShiftDecisionIn):
    pin: str = Field(pattern=r"^\d{4,6}$")


class SignupIn(BaseModel):
    shop_name: str = Field(min_length=1, max_length=80)
    owner_name: str | None = Field(default=None, max_length=80)
    owner_email: str | None = Field(default=None, max_length=254)
    owner_phone: str | None = Field(default=None, max_length=20)


class SignupStartIn(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    shop_name: str = Field(min_length=1, max_length=80)
    owner_name: str | None = Field(default=None, max_length=80)
    owner_phone: str | None = Field(default=None, max_length=20)


class SignupVerifyIn(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    code: str = Field(pattern=r"^\s*\d{6}\s*$")


class PushTokenIn(BaseModel):
    user_uuid: str = Field(min_length=36, max_length=36)
    token: str = Field(min_length=1, max_length=4096)
    platform: str = Field(pattern="^(android|ios|windows|web)$")


class SyncPushIn(BaseModel):
    # Checked record by record in app.sync (entity, uuid, payload, size).
    records: list = Field(max_length=500)


class AcceptOfflineIn(BaseModel):
    # Either the sales the owner checked, or all: true for every pending one.
    sale_uuids: list[Annotated[str, Field(max_length=40)]] = Field(default=[], max_length=500)
    all: bool = False


def create_app(
    settings: Settings | None = None,
    daraja: DarajaClient | None = None,
    push_sender: push.PushSender | None = None,
    mail: mailer.Mailer | None = None,
) -> FastAPI:
    """App factory: tests pass their own Settings and a fake Daraja; production reads env vars."""
    settings = settings or load_settings()
    daraja = daraja or DarajaClient()
    vault = Vault(settings.encryption_key) if settings.encryption_key else None
    mail = mail or mailer.mailer_from_settings(settings)
    billing_account = account_from_settings(settings)
    _hide_secrets_in_access_log()
    _show_hub_logs()

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        # Migrate on startup (not on import), so importing this module never touches disk.
        conn = connect(settings.db_path)
        try:
            migrate(conn)
        finally:
            conn.close()
        task = None
        if mail and settings.reminder_interval_minutes > 0:
            # The billing website is only worth linking when shops can pay there.
            pay_url = (
                f"{settings.public_url}/pay" if settings.public_url and billing_account else ""
            )
            task = asyncio.create_task(
                reminders.run_forever(
                    settings.db_path,
                    mail,
                    pay_url=pay_url,
                    every=timedelta(minutes=settings.reminder_interval_minutes),
                )
            )
        yield
        if task:
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task

    app = FastAPI(title="Duka POS Hub", version=settings.app_version, lifespan=lifespan)
    # FCM when configured, else log only. Tests swap in a recorder.
    app.state.push = push_sender or push.sender_from_settings(
        settings.fcm_project_id, settings.fcm_service_account_file
    )
    # Admin dashboard (/admin): its own login, CSRF checks and strict security headers.
    app.middleware("http")(admin_web.security_headers)
    app.mount(
        "/admin/static",
        StaticFiles(directory=str(Path(__file__).parent / "static")),
        name="admin-static",
    )

    def db() -> Iterator[sqlite3.Connection]:
        # One connection per request: sqlite3 connections must not be shared between
        # the threads FastAPI runs sync endpoints on.
        conn = connect(settings.db_path)
        try:
            yield conn
        finally:
            conn.close()

    Db = Annotated[sqlite3.Connection, Depends(db)]

    def shop_id(conn: Db, x_api_key: Annotated[str | None, Header()] = None) -> int:
        if not x_api_key:
            raise HTTPException(401, "Missing API key")
        row = conn.execute(
            "SELECT id FROM shops WHERE api_key_hash = ? AND active = 1", (token_hash(x_api_key),)
        ).fetchone()
        if row is None:
            raise HTTPException(401, "Invalid API key")
        return int(row["id"])

    ShopId = Annotated[int, Depends(shop_id)]

    @app.exception_handler(PaymentError)
    def payment_error(_: Request, e: PaymentError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    @app.exception_handler(DeviceError)
    def device_error(_: Request, e: DeviceError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    @app.exception_handler(SyncError)
    def sync_error(_: Request, e: SyncError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    @app.exception_handler(ShiftError)
    def shift_error(_: Request, e: ShiftError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    @app.exception_handler(push.PushError)
    def push_error(_: Request, e: push.PushError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    @app.exception_handler(AppPolicyError)
    def app_policy_error(_: Request, e: AppPolicyError) -> JSONResponse:
        return JSONResponse({"detail": e.message}, status_code=e.status)

    def current_device(
        conn: Db,
        x_device_token: Annotated[str | None, Header()] = None,
        x_app_version: Annotated[str | None, Header()] = None,
    ) -> dict:
        if not x_device_token:
            raise HTTPException(401, "Missing device token")
        # The app sends its version on every device call; storing it here means the admin
        # page shows it without the app having to make a separate check-in.
        device = Devices(conn, settings.public_url).authenticate(
            x_device_token, app_version=x_app_version
        )
        if device is None:
            raise HTTPException(401, "Invalid or revoked device token")
        return device

    CurrentDevice = Annotated[dict, Depends(current_device)]

    @app.get("/healthz")
    def healthz() -> dict[str, str]:
        return {"status": "ok", "version": settings.app_version}

    privacy_page = _privacy_page(settings.privacy_contact_email)

    @app.get("/privacy", response_class=HTMLResponse)
    def privacy() -> str:
        """Public privacy policy (Google Play needs its URL)."""
        return privacy_page

    @app.get("/v1/shop")
    def whoami(conn: Db, shop: ShopId) -> dict:
        """Lets the till test its Hub address and key ("Test connection")."""
        row = conn.execute("SELECT id, name FROM shops WHERE id = ?", (shop,)).fetchone()
        mpesa = conn.execute("SELECT 1 FROM daraja_configs WHERE shop_id = ?", (shop,)).fetchone()
        return {"shop_id": row["id"], "name": row["name"], "mpesa_ready": mpesa is not None}

    @app.post("/v1/payments/stk", status_code=201)
    def stk_push(body: StkPushIn, conn: Db, shop: ShopId) -> dict:
        if billing.status(conn, shop)["read_only"]:
            raise HTTPException(402, "This shop's subscription has ended. Renew it to sell again.")
        return Payments(conn, vault, daraja, settings.public_url).start(
            shop, sale_ref=body.sale_ref, amount=body.amount, phone=body.phone
        )

    @app.get("/v1/payments/stk/{request_id}")
    def stk_status(request_id: int, conn: Db, shop: ShopId) -> dict:
        return Payments(conn, vault, daraja, settings.public_url).status(shop, request_id)

    # The shop pays Duka POS (website / desktop app; never the Play build).
    def sub_pay(conn: sqlite3.Connection) -> SubscriptionPay:
        return SubscriptionPay(
            conn,
            daraja,
            billing_account,
            public_url=settings.public_url,
            callback_secret=settings.billing_callback_secret,
        )

    @app.get("/v1/billing/plans")
    def billing_plans(conn: Db, shop: ShopId) -> dict:
        return {"mpesa": billing_account is not None, "plans": payable_plans(conn)}

    @app.post("/v1/billing/stk", status_code=201)
    def billing_stk(body: SubscriptionPayIn, conn: Db, shop: ShopId) -> dict:
        return sub_pay(conn).start(shop, plan_code=body.plan, phone=body.phone)

    @app.get("/v1/billing/stk/{request_id}")
    def billing_stk_status(request_id: int, conn: Db, shop: ShopId) -> dict:
        return sub_pay(conn).status(shop, request_id)

    @app.post(BILLING_CALLBACK_PATH + "/{secret}")
    async def billing_callback(secret: str, request: Request) -> dict:
        try:
            body = await request.json()
        except ValueError:
            body = {}

        def record() -> None:
            conn = connect(settings.db_path)
            try:
                sub_pay(conn).callback(secret, body if isinstance(body, dict) else {})
            finally:
                conn.close()

        await run_in_threadpool(record)
        # VERIFY AGAINST OFFICIAL DOCS: Daraja callback acknowledgement format.
        return {"ResultCode": 0, "ResultDesc": "Accepted"}

    @app.post("/v1/invites", status_code=201)
    def create_invite(body: InviteIn, conn: Db, shop: ShopId) -> dict:
        return Devices(conn, settings.public_url).create_invite(
            shop,
            staff_name=body.staff_name,
            device_type=body.device_type,
            local_user_id=body.local_user_id,
            ttl_minutes=body.ttl_minutes,
        )

    @app.post("/v1/invites/redeem", status_code=201)
    def redeem_invite(body: RedeemInviteIn, conn: Db, request: Request) -> dict:
        # Behind a reverse proxy every caller shares the proxy's address; the overall
        # cap in Devices still limits guessing then.
        client = request.client.host if request.client else "unknown"
        return Devices(conn, settings.public_url).redeem_invite(
            code=body.code, device_name=body.device_name, client=client
        )

    @app.get("/v1/devices")
    def list_devices(conn: Db, shop: ShopId) -> dict:
        return {"devices": Devices(conn, settings.public_url).list_devices(shop)}

    @app.post("/v1/devices/{device_id}/revoke")
    def revoke_device(device_id: int, conn: Db, shop: ShopId) -> dict:
        return Devices(conn, settings.public_url).revoke_device(shop, device_id)

    @app.get("/v1/device/me")
    def device_me(conn: Db, device: CurrentDevice) -> dict:
        """This device's identity plus what the Hub wants it to do about updates.

        `app` is what the app applies: update = none | prompt | force, the minimum
        version, the admin's notes and where a Windows till can download the new build.
        """
        return {**device, "app": AppPolicy(conn).for_version(device.get("app_version"))}

    signer = (
        billing.LicenceSigner(settings.licence_signing_key)
        if settings.licence_signing_key
        else None
    )

    def licence_for(conn: sqlite3.Connection, shop: int) -> dict:
        if signer is None:
            raise HTTPException(503, "Licences are not set up on this Hub")
        state = billing.status(conn, shop)
        return state | {"token": signer.sign(state)}

    @app.post("/v1/signup", status_code=201)
    def signup_shop(body: SignupIn, conn: Db) -> dict:
        """A new owner's app creates its shop and gets the API key (shown once)."""
        if not settings.open_signup:
            signup.log.info("Open sign-up refused: HUB_OPEN_SIGNUP is off")
            raise HTTPException(403, "Sign-up is closed on this Hub")
        if vault is None:
            raise HTTPException(503, "Payments are not set up on this Hub")
        try:
            return signup.sign_up(conn, vault, **body.model_dump())
        except signup.SignupError as e:
            raise HTTPException(e.status, e.message) from e

    def email_signup_ready() -> tuple[mailer.Mailer, Vault]:
        if not settings.email_signup:
            signup.log.warning("Email sign-up refused: HUB_EMAIL_SIGNUP is off")
            raise HTTPException(403, "Sign-up is closed on this Hub")
        if mail is None or vault is None:
            signup.log.error(
                "Email sign-up refused: no email backend (HUB_EMAIL_BACKEND) or encryption key"
            )
            raise HTTPException(503, "Email sign-up is not set up on this Hub")
        return mail, vault

    @app.post("/v1/signup/start", status_code=202)
    def signup_start(body: SignupStartIn, conn: Db) -> dict:
        """Emails the owner a 6-digit code; the shop is made when it comes back."""
        sender, _ = email_signup_ready()
        try:
            return signup.start_email_signup(conn, sender, **body.model_dump())
        except signup.SignupError as e:
            raise HTTPException(e.status, e.message) from e

    @app.post("/v1/signup/verify", status_code=201)
    def signup_verify(body: SignupVerifyIn, conn: Db) -> dict:
        """Right code: creates the shop, its API key (shown once) and its trial."""
        _, shop_vault = email_signup_ready()
        try:
            return signup.verify_email_signup(conn, shop_vault, email=body.email, code=body.code)
        except signup.SignupError as e:
            raise HTTPException(e.status, e.message) from e

    @app.get("/v1/licence")
    def till_licence(conn: Db, shop: ShopId) -> dict:
        """The shop's subscription status, signed so the app can check it offline."""
        return licence_for(conn, shop)

    @app.get("/v1/device/licence")
    def device_licence(conn: Db, device: CurrentDevice) -> dict:
        return licence_for(conn, device["shop_id"])

    @app.post("/v1/devices/self", status_code=201)
    def register_self(body: SelfRegisterIn, conn: Db, shop: ShopId) -> dict:
        return Devices(conn, settings.public_url).register_self(shop, device_name=body.device_name)

    # Sync: device token only (never the shop API key), so a revoked device stops at once.
    @app.post("/v1/sync/push")
    def sync_push(body: SyncPushIn, conn: Db, device: CurrentDevice) -> dict:
        return Sync(conn).push(
            device["shop_id"], device["id"], body.records, _sync_limits(conn, device["shop_id"])
        )

    # Consolidation: the owner's device (shop key) checks sales a till made offline.
    @app.get("/v1/offline-sales")
    def offline_sales(conn: Db, shop: ShopId) -> dict:
        sales = consolidation.pending(conn, shop)
        return {"count": consolidation.count_pending(conn, shop), "sales": sales}

    @app.post("/v1/offline-sales/accept")
    def accept_offline_sales(body: AcceptOfflineIn, conn: Db, shop: ShopId) -> dict:
        if not body.all and not body.sale_uuids:
            raise HTTPException(400, "Give sale_uuids, or all: true")
        done = consolidation.accept(conn, shop, None if body.all else body.sale_uuids)
        return {"accepted": done, "count": consolidation.count_pending(conn, shop)}

    @app.get("/v1/sync/pull")
    def sync_pull(conn: Db, device: CurrentDevice, since: int = 0, limit: int = MAX_PULL) -> dict:
        return Sync(conn).pull(device["shop_id"], since, limit)

    # Phone shifts: the phone asks and checks with its device token. Deciding needs the
    # shop API key, which only the main till has, so a phone can never approve itself.
    @app.post("/v1/shifts", status_code=201)
    def shift_request(
        body: ShiftRequestIn,
        conn: Db,
        device: CurrentDevice,
        request: Request,
        later: BackgroundTasks,
    ) -> dict:
        shifts = Shifts(conn)
        view = shifts.request(device, body.user_uuid)
        if shifts.created:
            tokens = push.approver_tokens(
                conn, device["shop_id"], skip_device=device["id"], skip_user=body.user_uuid
            )
            if tokens:
                later.add_task(
                    push.send_all,
                    request.app.state.push,
                    tokens,
                    push.shift_request_message(view),
                    settings.db_path,
                )
        return view

    @app.get("/v1/shifts/{request_id}")
    def shift_status(request_id: int, conn: Db, device: CurrentDevice) -> dict:
        return Shifts(conn).get_for_device(device, request_id)

    @app.get("/v1/shift-requests")
    def shift_list(conn: Db, shop: ShopId) -> dict:
        return {"requests": Shifts(conn).live(shop)}

    @app.post("/v1/shift-requests/{request_id}/decide")
    def shift_decide(request_id: int, body: ShiftDecisionIn, conn: Db, shop: ShopId) -> dict:
        return Shifts(conn).decide(shop, request_id, body.decision, body.approver_uuid)

    # Phase 5: the owner or a manager decides on their own linked phone. The device token
    # proves the phone belongs to the shop, the PIN proves who is deciding.
    @app.get("/v1/device/shift-requests")
    def device_shift_list(conn: Db, device: CurrentDevice) -> dict:
        return {"requests": Shifts(conn).live(device["shop_id"])}

    @app.post("/v1/device/shift-requests/{request_id}/decide")
    def device_shift_decide(
        request_id: int, body: DeviceShiftDecisionIn, conn: Db, device: CurrentDevice
    ) -> dict:
        return Shifts(conn).decide_on_device(
            device, request_id, body.decision, body.approver_uuid, body.pin
        )

    # Push tokens for the person logged in on this device. Nothing is sent until a push
    # provider (Firebase) is configured: LogPushSender only logs.
    @app.put("/v1/device/me/push-token", status_code=204)
    def push_token_set(body: PushTokenIn, conn: Db, device: CurrentDevice) -> None:
        push.register_token(conn, device, body.user_uuid, body.token, body.platform)

    @app.delete("/v1/device/me/push-token", status_code=204)
    def push_token_clear(conn: Db, device: CurrentDevice) -> None:
        push.clear_token(conn, device)

    @app.post(CALLBACK_PATH + "/{secret}")
    async def callback(secret: str, request: Request) -> dict:
        # Read the body ourselves: a malformed body must still be "accepted", so
        # Safaricom doesn't keep retrying, and nothing about our state leaks.
        try:
            body = await request.json()
        except ValueError:
            body = {}

        def record() -> None:
            conn = connect(settings.db_path)
            try:
                Payments(conn, vault, daraja, settings.public_url).callback(
                    secret, body if isinstance(body, dict) else {}
                )
            finally:
                conn.close()

        await run_in_threadpool(record)  # SQLite is blocking: keep it off the event loop
        # VERIFY AGAINST OFFICIAL DOCS: Daraja callback acknowledgement format.
        return {"ResultCode": 0, "ResultDesc": "Accepted"}

    @app.post(IPN_PATH + "/{secret}")
    async def ncba_notification(secret: str, request: Request) -> dict:
        """NCBA payment notification. Reply shape from NCBA's push notification guide."""
        try:
            body = await request.json()
        except ValueError:
            body = None
        if not isinstance(body, dict) or vault is None:
            return {"ResultCode": "1", "ResultDesc": "Rejected"}

        def record() -> bool:
            conn = connect(settings.db_path)
            try:
                return NcbaIpn(conn, vault).receive(secret, body)
            finally:
                conn.close()

        ok = await run_in_threadpool(record)
        return (
            {"ResultCode": "0", "ResultDesc": "Accepted"}
            if ok
            else {"ResultCode": "1", "ResultDesc": "Rejected"}
        )

    app.include_router(admin_web.admin_router(settings, vault))
    # Billing website: owners sign in with an email code and pay by M-Pesa.
    app.include_router(
        owner_web.owner_router(settings, mail, sub_pay, mpesa_ready=billing_account is not None)
    )
    # Public website: home, pricing, download, terms.
    app.include_router(
        site_web.site_router(settings, pay_ready=bool(mail) and billing_account is not None)
    )
    return app


def _sync_limits(conn: sqlite3.Connection, shop_id: int) -> SyncLimits:
    """What the shop's subscription lets its devices sync (docs/Hub_Required_Plan.md)."""
    sub = billing.status(conn, shop_id)
    if sub["status"] == "suspended":
        # Sales made after the suspension are refused. updated_at is when it was suspended.
        row = conn.execute(
            "SELECT updated_at FROM subscriptions WHERE shop_id = ?", (shop_id,)
        ).fetchone()
        until = billing.parse(row["updated_at"]) if row and row["updated_at"] else None
    else:
        until = billing.parse(sub["grace_until"])
    return SyncLimits(max_products=sub["max_products"], sales_until=until)


def _app_from_env() -> FastAPI:
    return create_app()


# `uvicorn app.main:app` imports this. Tests never touch it (they call create_app()).
app = _app_from_env()
