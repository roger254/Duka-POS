"""Phase 5 without Firebase: push tokens, who gets told, and deciding on a phone with a PIN."""

import base64
import json
import logging

import bcrypt
import httpx
import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

from app import push as push_module
from app import shifts as shifts_module
from app.config import Settings
from app.db import connect, migrate
from app.main import create_app
from tests.test_shifts import CASHIER, MANAGER, OWNER, STOREKEEPER, ask, status
from tests.test_sync import auth, push, rec
from tests.test_sync import hub as hub  # noqa: F401  (pytest fixture)

PINS = {OWNER: "2580", MANAGER: "4826", CASHIER: "1357", STOREKEEPER: "9024"}


def _hash(pin: str) -> str:
    # The app hashes with Dart's bcrypt package, which writes $2a$. Cost 4 keeps tests fast.
    return bcrypt.hashpw(pin.encode(), bcrypt.gensalt(4)).decode().replace("$2b$", "$2a$", 1)


class Recorder:
    def __init__(self):
        self.sent: list[tuple[str, dict]] = []

    def send(self, token: str, data: dict[str, str]) -> bool:
        self.sent.append((token, data))
        return token != "dead"


@pytest.fixture
def shop(hub):  # noqa: F811
    """Shop 1 with people (and PIN hashes), a closing time, and the owner's own phone."""
    r = push(
        hub,
        "till",
        rec(
            "users",
            OWNER,
            name="Amina",
            is_owner=True,
            active=True,
            permissions=[],
            pin_hash=_hash(PINS[OWNER]),
        ),
        rec(
            "users",
            MANAGER,
            name="Juma",
            active=True,
            permissions=["sell", "manageUsers"],
            pin_hash=_hash(PINS[MANAGER]),
        ),
        rec(
            "users",
            CASHIER,
            name="Brian",
            active=True,
            permissions=["sell"],
            pin_hash=_hash(PINS[CASHIER]),
        ),
        rec(
            "users",
            STOREKEEPER,
            name="Wanjiru",
            active=True,
            permissions=["stockIn"],
            pin_hash=_hash(PINS[STOREKEEPER]),
        ),
        rec("shop_settings", "shop", shop_name="Mama Njeri Hardware", close_time="19:00"),
    )
    assert r.status_code == 200, r.text
    c = hub["client"]
    code = c.post(
        "/v1/invites", json={"staff_name": "Amina", "device_type": "phone"}, headers=hub["api"]
    ).json()["code"]
    hub["owner_phone"] = c.post(
        "/v1/invites/redeem", json={"code": code, "device_name": "Amina's phone"}
    ).json()
    hub["recorder"] = Recorder()
    c.app.state.push = hub["recorder"]
    return hub


def set_token(hub, device, user, token, platform="android"):
    return hub["client"].put(
        "/v1/device/me/push-token",
        json={"user_uuid": user, "token": token, "platform": platform},
        headers=auth(hub[device]),
    )


def decide_on_phone(hub, request_id, decision, approver=OWNER, pin=None, device="owner_phone"):
    return hub["client"].post(
        f"/v1/device/shift-requests/{request_id}/decide",
        json={"decision": decision, "approver_uuid": approver, "pin": pin or PINS[approver]},
        headers=auth(hub[device]),
    )


def test_migration_v5_adds_push_tokens_and_pin_attempts(tmp_path):
    conn = connect(str(tmp_path / "v.sqlite3"))
    migrate(conn)
    tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    assert {"push_tokens", "pin_attempts"} <= tables
    assert conn.execute("PRAGMA user_version").fetchone()[0] >= 5
    conn.close()


def test_a_new_request_pushes_to_approvers_only_once(shop):
    assert set_token(shop, "owner_phone", OWNER, "tok-owner").status_code == 204
    assert set_token(shop, "till", MANAGER, "tok-manager", platform="windows").status_code == 204
    # The cashier's own phone has a token too, but cashiers can't approve.
    assert set_token(shop, "phone", CASHIER, "tok-cashier").status_code == 204

    req = ask(shop).json()
    sent = shop["recorder"].sent
    assert sorted(t for t, _ in sent) == ["tok-manager", "tok-owner"]
    assert sent[0][1] == {
        "kind": "shift_request",
        "request_id": str(req["id"]),
        "user_name": "Brian",
        "device_name": "Phone",
    }

    ask(shop)  # asking again reuses the request: no second push
    assert len(shop["recorder"].sent) == 2


def test_tokens_are_replaced_cleared_and_checked(shop):
    assert set_token(shop, "owner_phone", OWNER, "old").status_code == 204
    assert set_token(shop, "owner_phone", OWNER, "new").status_code == 204
    rows = shop["conn"].execute("SELECT token FROM push_tokens").fetchall()
    assert [r["token"] for r in rows] == ["new"]

    r = shop["client"].delete("/v1/device/me/push-token", headers=auth(shop["owner_phone"]))
    assert r.status_code == 204
    assert shop["conn"].execute("SELECT COUNT(*) FROM push_tokens").fetchone()[0] == 0

    assert set_token(shop, "owner_phone", "0" * 36, "x").status_code == 404  # unknown person
    assert set_token(shop, "owner_phone", OWNER, "x", platform="fax").status_code == 422
    assert (
        shop["client"]
        .put(
            "/v1/device/me/push-token",
            json={"user_uuid": OWNER, "token": "x", "platform": "android"},
            headers=shop["api"],
        )
        .status_code
        == 401
    ), "the shop API key is not a device"


def test_a_failing_sender_does_not_fail_the_request(shop):
    class Broken:
        def send(self, token, data):
            raise RuntimeError("provider down")

    shop["client"].app.state.push = Broken()
    set_token(shop, "owner_phone", OWNER, "tok-owner")
    assert ask(shop).status_code == 201


def test_owner_approves_on_their_phone_with_their_pin(shop):
    req = ask(shop).json()
    listed = shop["client"].get("/v1/device/shift-requests", headers=auth(shop["owner_phone"]))
    assert [x["id"] for x in listed.json()["requests"]] == [req["id"]]

    r = decide_on_phone(shop, req["id"], "approve")
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "approved"
    assert status(shop, req["id"])["status"] == "approved"
    row = (
        shop["conn"]
        .execute("SELECT decided_by_user_uuid FROM shift_requests WHERE id = ?", (req["id"],))
        .fetchone()
    )
    assert row[0] == OWNER

    assert (
        decide_on_phone(shop, req["id"], "revoke", approver=MANAGER).json()["status"] == "revoked"
    )


def test_phone_decisions_need_the_right_pin_and_an_approver(shop):
    req = ask(shop).json()
    assert decide_on_phone(shop, req["id"], "approve", pin="0000").status_code == 403
    assert decide_on_phone(shop, req["id"], "approve", pin="12").status_code == 422
    # The right PIN of someone who can't approve.
    assert decide_on_phone(shop, req["id"], "approve", approver=STOREKEEPER).status_code == 403
    # Nobody approves their own shift, even with their PIN on another phone.
    assert decide_on_phone(shop, req["id"], "approve", approver=CASHIER).status_code == 403
    assert status(shop, req["id"])["status"] == "pending"


def test_wrong_pins_are_capped(shop, monkeypatch):
    monkeypatch.setattr(shifts_module, "MAX_WRONG_PINS", 3)
    req = ask(shop).json()
    for _ in range(3):
        assert decide_on_phone(shop, req["id"], "approve", pin="0000").status_code == 403
    # Even the right PIN is refused until the window passes.
    assert decide_on_phone(shop, req["id"], "approve").status_code == 429
    # Another device guessing the same person's PIN is capped too.
    assert decide_on_phone(shop, req["id"], "approve", device="till").status_code == 429


# ---------------------------------------------------------------- FCM sender (no network)


def _service_account() -> tuple[dict, rsa.RSAPrivateKey]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()
    return {"client_email": "hub@duka-test.iam.gserviceaccount.com", "private_key": pem}, key


def test_fcm_sender_gets_a_token_once_and_sends_v1_messages():
    account, key = _service_account()
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request)
        if request.url == push_module.GOOGLE_TOKEN_URL:
            form = dict(x.split("=", 1) for x in request.content.decode().split("&"))
            assert form["grant_type"] == "urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer"
            header, claims, signature = form["assertion"].split(".")
            pad = lambda s: s + "=" * (-len(s) % 4)  # noqa: E731
            body = json.loads(base64.urlsafe_b64decode(pad(claims)))
            assert body["iss"] == account["client_email"]
            assert body["scope"] == push_module.FCM_SCOPE
            assert body["exp"] - body["iat"] == 3600
            key.public_key().verify(
                base64.urlsafe_b64decode(pad(signature)),
                f"{header}.{claims}".encode(),
                padding.PKCS1v15(),
                hashes.SHA256(),
            )
            return httpx.Response(200, json={"access_token": "at-1", "expires_in": 3600})
        assert request.headers["Authorization"] == "Bearer at-1"
        assert str(request.url).endswith("/v1/projects/duka-test/messages:send")
        msg = json.loads(request.content)["message"]
        if msg["token"] == "gone":
            return httpx.Response(404, json={"error": {"status": "NOT_FOUND"}})
        assert msg["data"]["kind"] == "shift_request"
        assert msg["notification"]["title"] == "Shift request"
        assert msg["android"] == {"priority": "high"}
        return httpx.Response(200, json={"name": "projects/duka-test/messages/1"})

    sender = push_module.FcmPushSender(
        "duka-test", account, http=httpx.Client(transport=httpx.MockTransport(handler))
    )
    data = {"kind": "shift_request", "request_id": "1", "user_name": "Brian", "device_name": "P"}
    assert sender.send("tok-a", data) is True
    assert sender.send("tok-b", data) is True
    assert sender.send("gone", data) is False
    assert sum(1 for c in calls if c.url == push_module.GOOGLE_TOKEN_URL) == 1, "token reused"


def test_dead_tokens_are_deleted_after_sending(shop):
    set_token(shop, "owner_phone", OWNER, "dead")
    set_token(shop, "till", MANAGER, "alive", platform="windows")
    ask(shop)
    left = [r[0] for r in shop["conn"].execute("SELECT token FROM push_tokens ORDER BY token")]
    assert left == ["alive"]


def test_startup_says_whether_push_is_on(tmp_path, caplog):
    caplog.set_level(logging.INFO, logger="duka_hub")
    create_app(Settings(app_version="t", db_path=str(tmp_path / "h.sqlite3")))
    assert "push: off" in caplog.text

    account, _ = _service_account()
    key_file = tmp_path / "firebase-service-account.json"
    key_file.write_text(json.dumps(account), encoding="utf-8")
    caplog.clear()
    create_app(
        Settings(
            app_version="t",
            db_path=str(tmp_path / "h.sqlite3"),
            fcm_project_id="duka-test",
            fcm_service_account_file=str(key_file),
        )
    )
    assert "push: Firebase Cloud Messaging on for project duka-test" in caplog.text
    assert account["private_key"] not in caplog.text
    # Our lines reach `docker compose logs`: a handler of our own at INFO.
    hub_logger = logging.getLogger("duka_hub")
    assert hub_logger.level == logging.INFO and hub_logger.handlers


def test_sender_from_settings_falls_back_to_logging(tmp_path):
    assert isinstance(push_module.sender_from_settings("", ""), push_module.LogPushSender)
    missing = str(tmp_path / "nope.json")
    assert isinstance(push_module.sender_from_settings("p", missing), push_module.LogPushSender)
    broken = tmp_path / "broken.json"
    broken.write_text("{not json", encoding="utf-8")
    assert isinstance(push_module.sender_from_settings("p", str(broken)), push_module.LogPushSender)
    account, _ = _service_account()
    good = tmp_path / "firebase-service-account.json"
    good.write_text(json.dumps(account), encoding="utf-8")
    assert isinstance(push_module.sender_from_settings("p", str(good)), push_module.FcmPushSender)
