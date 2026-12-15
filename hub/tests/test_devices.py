import json

import pytest
from fastapi.testclient import TestClient

from app import devices
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key, token_hash
from app.main import create_app
from app.payments import create_shop

PUBLIC = "https://hub.example.test"


@pytest.fixture
def hub(tmp_path):
    """A Hub on a temp database with two shops."""
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(
        Settings(app_version="9.9.9-test", db_path=db_path, encryption_key=key, public_url=PUBLIC)
    )
    with TestClient(app) as client:
        conn = connect(db_path)
        vault = Vault(key)
        _, api_key = create_shop(conn, vault, "Mama Njeri Hardware")
        _, other_key = create_shop(conn, vault, "Duka Jirani")
        yield {
            "client": client,
            "conn": conn,
            "headers": {"X-Api-Key": api_key},
            "other": {"X-Api-Key": other_key},
        }
        conn.close()


def invite(hub, device_type="phone", **extra):
    body = {"staff_name": "Wanjiru", "device_type": device_type} | extra
    r = hub["client"].post("/v1/invites", json=body, headers=hub["headers"])
    assert r.status_code == 201, r.text
    return r.json()


def redeem(hub, code, name="Wanjiru's phone"):
    return hub["client"].post("/v1/invites/redeem", json={"code": code, "device_name": name})


# ---------------------------------------------------------------- invites


def test_invites_need_the_shop_api_key(hub):
    c = hub["client"]
    assert (
        c.post("/v1/invites", json={"staff_name": "A", "device_type": "phone"}).status_code == 401
    )
    assert c.get("/v1/devices").status_code == 401
    assert c.post("/v1/devices/1/revoke").status_code == 401


def test_invite_code_is_six_digits_hashed_and_in_the_qr(hub):
    inv = invite(hub, local_user_id=7)
    assert len(inv["code"]) == 6 and inv["code"].isdigit()
    qr = json.loads(inv["qr_payload"])
    assert qr == {"hub_url": PUBLIC, "code": inv["code"], "expires_at": inv["expires_at"]}
    row = hub["conn"].execute("SELECT code_hash, local_user_id FROM invites").fetchone()
    assert row["code_hash"] == token_hash(inv["code"]) and inv["code"] not in row["code_hash"]
    assert row["local_user_id"] == 7


def test_redeem_registers_the_device_once_and_token_works(hub):
    inv = invite(hub)
    r = redeem(hub, inv["code"])
    assert r.status_code == 201, r.text
    dev = r.json()
    assert dev["shop_name"] == "Mama Njeri Hardware"
    assert dev["device_type"] == "phone" and dev["receipt_prefix"] == "PH1"
    assert dev["staff_name"] == "Wanjiru"

    # The token is never stored, only its hash.
    stored = hub["conn"].execute("SELECT token_hash FROM devices").fetchone()[0]
    assert stored == token_hash(dev["device_token"])

    me = hub["client"].get("/v1/device/me", headers={"X-Device-Token": dev["device_token"]})
    assert me.status_code == 200 and me.json()["receipt_prefix"] == "PH1"

    # Single use: a second redeem looks like a wrong code.
    again = redeem(hub, inv["code"])
    assert again.status_code == 404


def test_receipt_prefixes_count_tills_and_phones_separately(hub):
    prefixes = [
        redeem(hub, invite(hub, t)["code"]).json()["receipt_prefix"]
        for t in ("till", "phone", "till")
    ]
    assert prefixes == ["TILL1", "PH1", "TILL2"]


def test_expired_and_wrong_codes_are_refused(hub):
    inv = invite(hub)
    hub["conn"].execute("UPDATE invites SET expires_at = '2020-01-01T00:00:00Z'")
    assert redeem(hub, inv["code"]).status_code == 410
    wrong = "000000" if inv["code"] != "000000" else "111111"
    assert redeem(hub, wrong).status_code == 404
    assert redeem(hub, "12ab56").status_code == 400
    assert hub["conn"].execute("SELECT COUNT(*) FROM devices").fetchone()[0] == 0


def test_expired_invites_free_their_code(hub):
    conn = hub["conn"]
    inv = invite(hub)
    conn.execute("UPDATE invites SET expires_at = '2020-01-01T00:00:00Z'")
    invite(hub)  # purges the expired one
    left = conn.execute(
        "SELECT COUNT(*) FROM invites WHERE code_hash = ?", (token_hash(inv["code"]),)
    )
    assert left.fetchone()[0] == 0


def test_a_used_code_can_be_issued_again(hub):
    conn = hub["conn"]
    inv = invite(hub)
    assert redeem(hub, inv["code"]).status_code == 201
    # Simulate the random generator picking the same code for a new invite.
    conn.execute(
        "INSERT INTO invites (shop_id, staff_name, device_type, code_hash, expires_at) "
        "VALUES (1, 'Brian', 'till', ?, '2999-01-01T00:00:00Z')",
        (token_hash(inv["code"]),),
    )
    r = redeem(hub, inv["code"], "Till 2")
    assert r.status_code == 201 and r.json()["staff_name"] == "Brian"


def test_wrong_guesses_are_rate_limited_per_client(hub, monkeypatch):
    monkeypatch.setattr(devices, "MAX_FAILURES_PER_CLIENT", 3)
    inv = invite(hub)
    wrong = "000000" if inv["code"] != "000000" else "111111"
    for _ in range(3):
        assert redeem(hub, wrong).status_code == 404
    # Now even the right code is refused until the window passes.
    blocked = redeem(hub, inv["code"])
    assert blocked.status_code == 429 and "15 minutes" in blocked.json()["detail"]

    # Old attempts fall out of the window.
    hub["conn"].execute("UPDATE invite_attempts SET attempted_at = '2020-01-01T00:00:00Z'")
    assert redeem(hub, inv["code"]).status_code == 201


def test_overall_cap_stops_guessing_from_many_addresses(hub, monkeypatch):
    monkeypatch.setattr(devices, "MAX_FAILURES_OVERALL", 5)
    conn = hub["conn"]
    inv = invite(hub)
    d = devices.Devices(conn)
    wrong = "000000" if inv["code"] != "000000" else "111111"
    for i in range(5):
        with pytest.raises(devices.DeviceError):
            d.redeem_invite(code=wrong, device_name="x", client=f"10.0.0.{i}")
    with pytest.raises(devices.DeviceError) as e:
        d.redeem_invite(code=inv["code"], device_name="x", client="10.0.0.99")
    assert e.value.status == 429


# ---------------------------------------------------------------- devices


def test_list_and_revoke_devices_only_for_own_shop(hub):
    c = hub["client"]
    dev = redeem(hub, invite(hub)["code"]).json()
    token = {"X-Device-Token": dev["device_token"]}

    listed = c.get("/v1/devices", headers=hub["headers"]).json()["devices"]
    assert [d["name"] for d in listed] == ["Wanjiru's phone"] and listed[0]["revoked_at"] is None
    assert c.get("/v1/devices", headers=hub["other"]).json()["devices"] == []
    assert c.post(f"/v1/devices/{dev['device_id']}/revoke", headers=hub["other"]).status_code == 404

    url = f"/v1/devices/{dev['device_id']}/revoke"
    r = c.post(url, headers=hub["headers"])
    assert r.status_code == 200 and r.json()["revoked_at"]
    # Revoking twice keeps the first time.
    assert c.post(url, headers=hub["headers"]).json() == r.json()

    assert c.get("/v1/device/me", headers=token).status_code == 401
    assert c.get("/v1/device/me").status_code == 401


# ---------------------------------------------------------------- migration


def test_v1_database_upgrades_to_v2_keeping_shops(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    conn.execute("BEGIN")
    for statement in _split(MIGRATIONS[0]):
        conn.execute(statement)
    conn.execute("PRAGMA user_version = 1")
    conn.execute("COMMIT")
    shop_id, api_key = create_shop(conn, Vault(new_encryption_key()), "Old Shop")

    assert migrate(conn) >= 2
    shop = conn.execute("SELECT name, api_key_hash FROM shops WHERE id = ?", (shop_id,)).fetchone()
    assert shop["name"] == "Old Shop" and shop["api_key_hash"] == token_hash(api_key)
    tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    assert {"devices", "invites", "invite_attempts"} <= tables
    conn.close()
