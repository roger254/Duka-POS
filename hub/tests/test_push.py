"""Phase 5 without Firebase: push tokens, who gets told, and deciding on a phone with a PIN."""

import bcrypt
import pytest

from app import shifts as shifts_module
from app.db import connect, migrate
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

    def send(self, token: str, data: dict[str, str]) -> None:
        self.sent.append((token, data))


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
