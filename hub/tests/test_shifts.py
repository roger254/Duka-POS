from datetime import UTC, datetime

import pytest

from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key
from app.payments import create_shop
from app.shifts import Shifts, shift_end
from tests.test_sync import auth, new_uuid, push, rec
from tests.test_sync import hub as hub  # noqa: F401  (pytest fixture)

OWNER = new_uuid()
MANAGER = new_uuid()
CASHIER = new_uuid()
STOREKEEPER = new_uuid()


@pytest.fixture
def shop(hub):  # noqa: F811
    """Shop 1 with its people and closing time synced from the till."""
    r = push(
        hub,
        "till",
        rec("users", OWNER, name="Amina", is_owner=True, active=True, permissions=[]),
        rec("users", MANAGER, name="Juma", active=True, permissions=["sell", "manageUsers"]),
        rec("users", CASHIER, name="Brian", active=True, permissions=["sell"]),
        rec("users", STOREKEEPER, name="Wanjiru", active=True, permissions=["stockIn"]),
        rec("shop_settings", "shop", shop_name="Mama Njeri Hardware", close_time="19:00"),
    )
    assert r.status_code == 200, r.text
    return hub


def ask(hub, user=CASHIER, device="phone"):
    return hub["client"].post("/v1/shifts", json={"user_uuid": user}, headers=auth(hub[device]))


def decide(hub, request_id, decision, approver=OWNER, headers=None):
    return hub["client"].post(
        f"/v1/shift-requests/{request_id}/decide",
        json={"decision": decision, "approver_uuid": approver},
        headers=headers if headers is not None else hub["api"],
    )


def status(hub, request_id, device="phone"):
    r = hub["client"].get(f"/v1/shifts/{request_id}", headers=auth(hub[device]))
    assert r.status_code == 200, r.text
    return r.json()


def test_phone_asks_owner_approves_until_closing_time(shop):
    r = ask(shop)
    assert r.status_code == 201, r.text
    req = r.json()
    assert (req["status"], req["user_name"], req["device_name"]) == ("pending", "Brian", "Phone")
    assert req["server_time"].endswith("Z")
    assert ask(shop).json()["id"] == req["id"], "asking again reuses the request"

    waiting = shop["client"].get("/v1/shift-requests", headers=shop["api"]).json()["requests"]
    assert [w["id"] for w in waiting] == [req["id"]]

    approved = decide(shop, req["id"], "approve")
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"
    assert approved.json()["expires_at"] is not None
    assert status(shop, req["id"])["status"] == "approved"

    revoked = decide(shop, req["id"], "revoke", approver=MANAGER)
    assert revoked.json()["status"] == "revoked"
    assert status(shop, req["id"])["status"] == "revoked"
    assert ask(shop).json()["id"] != req["id"], "after a revoke the phone asks afresh"


def test_decline_and_double_decisions(shop):
    req = ask(shop).json()
    assert decide(shop, req["id"], "decline").json()["status"] == "declined"
    assert decide(shop, req["id"], "approve").status_code == 409
    assert decide(shop, req["id"], "revoke").status_code == 409


def test_a_phone_cannot_decide_and_only_owner_or_manager_may(shop):
    req = ask(shop).json()
    # No API key: a phone's device token is not enough.
    assert decide(shop, req["id"], "approve", headers=auth(shop["phone"])).status_code == 401
    # A cashier or storekeeper can't approve, even from the till.
    assert decide(shop, req["id"], "approve", approver=STOREKEEPER).status_code == 403
    assert decide(shop, req["id"], "approve", approver=CASHIER).status_code == 403


def test_nobody_approves_their_own_shift(shop):
    req = ask(shop, user=MANAGER).json()
    assert decide(shop, req["id"], "approve", approver=MANAGER).status_code == 403
    assert decide(shop, req["id"], "approve", approver=OWNER).status_code == 200


def test_only_people_who_sell_and_are_on_the_hub_can_ask(shop):
    assert ask(shop, user=STOREKEEPER).status_code == 403
    assert ask(shop, user=new_uuid()).status_code == 404


def test_requests_stay_inside_their_shop_and_device(shop):
    req = ask(shop).json()
    # The other shop's till can't read or decide it.
    r = shop["client"].get(f"/v1/shifts/{req['id']}", headers=auth(shop["other"]))
    assert r.status_code == 404
    # Shop 1's own till didn't ask for it either.
    r = shop["client"].get(f"/v1/shifts/{req['id']}", headers=auth(shop["till"]))
    assert r.status_code == 404


@pytest.mark.parametrize(
    ("now_utc", "close", "ends_utc"),
    [
        # 10:00 in Nairobi (07:00 UTC), closing 19:00 -> 16:00 UTC the same day.
        ("2026-12-16T07:00:00Z", "19:00", "2026-12-16T16:00:00Z"),
        # Already past closing (20:00 Nairobi): until midnight Nairobi = 21:00 UTC.
        ("2026-12-16T17:00:00Z", "19:00", "2026-12-16T21:00:00Z"),
        # No closing time set: midnight.
        ("2026-12-16T07:00:00Z", None, "2026-12-16T21:00:00Z"),
        # Garbage is ignored.
        ("2026-12-16T07:00:00Z", "7pm", "2026-12-16T21:00:00Z"),
    ],
)
def test_shift_end(now_utc, close, ends_utc):
    now = datetime.strptime(now_utc, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    end = shift_end(now, close)
    assert end.strftime("%Y-%m-%dT%H:%M:%SZ") == ends_utc


def test_expired_shifts_and_stale_requests_stop_counting(shop):
    req = ask(shop).json()
    decide(shop, req["id"], "approve")
    conn = shop["conn"]
    later = datetime(2099, 1, 1, tzinfo=UTC)
    shifts = Shifts(conn, now=later)
    device = {"id": shop["phone"]["device_id"], "shop_id": 1}
    assert shifts.get_for_device(device, req["id"])["status"] == "expired"
    assert shifts.live(1) == []


def test_v3_database_upgrades_to_v4(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in (1, 2, 3):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 4
    assert conn.execute("SELECT COUNT(*) FROM shift_requests").fetchone()[0] == 0
    assert conn.execute("SELECT COUNT(*) FROM shops").fetchone()[0] == 1
    conn.close()
