import uuid as uuidlib

import pytest
from fastapi.testclient import TestClient

from app import sync
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key
from app.main import create_app
from app.payments import create_shop


@pytest.fixture
def hub(tmp_path):
    """A Hub with two shops. Shop 1 has its till (self-registered) and a linked phone."""
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(
        Settings(app_version="9.9.9-test", db_path=db_path, encryption_key=key, public_url="")
    )
    with TestClient(app) as client:
        conn = connect(db_path)
        vault = Vault(key)
        _, api_key = create_shop(conn, vault, "Mama Njeri Hardware")
        _, other_key = create_shop(conn, vault, "Duka Jirani")

        def register(api: str) -> dict:
            r = client.post(
                "/v1/devices/self", json={"device_name": "Till"}, headers={"X-Api-Key": api}
            )
            assert r.status_code == 201, r.text
            return r.json()

        till = register(api_key)
        code = client.post(
            "/v1/invites",
            json={"staff_name": "Wanjiru", "device_type": "phone"},
            headers={"X-Api-Key": api_key},
        ).json()["code"]
        phone = client.post(
            "/v1/invites/redeem", json={"code": code, "device_name": "Phone"}
        ).json()
        other_till = register(other_key)
        yield {
            "client": client,
            "conn": conn,
            "api": {"X-Api-Key": api_key},
            "till": till,
            "phone": phone,
            "other": other_till,
        }
        conn.close()


def auth(device: dict) -> dict:
    return {"X-Device-Token": device["device_token"]}


def new_uuid() -> str:
    return str(uuidlib.uuid4())


def push(hub, device: str, *records: dict):
    return hub["client"].post(
        "/v1/sync/push", json={"records": list(records)}, headers=auth(hub[device])
    )


def pull(hub, device: str, since: int = 0, limit: int = 500) -> dict:
    r = hub["client"].get(
        "/v1/sync/pull", params={"since": since, "limit": limit}, headers=auth(hub[device])
    )
    assert r.status_code == 200, r.text
    return r.json()


def rec(entity: str, uid: str, **payload) -> dict:
    return {"entity": entity, "uuid": uid, "payload": payload}


# ---------------------------------------------------------------- devices and auth


def test_till_registers_itself_and_prefixes_count_per_type(hub):
    assert hub["till"]["receipt_prefix"] == "TILL1"
    assert hub["phone"]["receipt_prefix"] == "PH1"
    assert hub["other"]["receipt_prefix"] == "TILL1"  # another shop counts from 1
    flag = (
        hub["conn"]
        .execute("SELECT self_registered FROM devices WHERE id = ?", (hub["till"]["device_id"],))
        .fetchone()[0]
    )
    assert flag == 1


def test_sync_needs_a_live_device_token_not_the_api_key(hub):
    c = hub["client"]
    assert c.get("/v1/sync/pull").status_code == 401
    assert c.get("/v1/sync/pull", headers=hub["api"]).status_code == 401
    assert c.post("/v1/sync/push", json={"records": []}, headers=hub["api"]).status_code == 401
    assert c.post("/v1/devices/self", json={"device_name": "x"}).status_code == 401

    c.post(f"/v1/devices/{hub['phone']['device_id']}/revoke", headers=hub["api"])
    assert c.get("/v1/sync/pull", headers=auth(hub["phone"])).status_code == 401
    assert push(hub, "phone").status_code == 401


# ---------------------------------------------------------------- merge rules


def test_append_only_rows_are_kept_once(hub):
    entry = rec("stock_ledger", new_uuid(), product_uuid=new_uuid(), change="5")
    first = push(hub, "till", entry).json()
    assert first == {"accepted": 1, "ignored": 0, "seq": 1, "rejected": []}
    # A retry after a dropped connection, or another device sending a changed copy: ignored.
    changed = rec("stock_ledger", entry["uuid"], product_uuid=new_uuid(), change="99")
    again = push(hub, "phone", entry, changed).json()
    assert again == {"accepted": 0, "ignored": 2, "seq": 1, "rejected": []}
    assert pull(hub, "phone")["records"][0]["payload"]["change"] == "5"


def test_sale_status_only_moves_forward(hub):
    sale = new_uuid()
    push(hub, "phone", rec("sales", sale, status="paid", total_cents=650))
    # An old offline copy that still says "awaiting" can't undo the payment.
    assert (
        push(hub, "till", rec("sales", sale, status="awaiting_payment", total_cents=650)).json()[
            "ignored"
        ]
        == 1
    )
    cancel = push(hub, "till", rec("sales", sale, status="cancelled", total_cents=650, reason="x"))
    assert cancel.json()["accepted"] == 1
    # ... and a late "paid" can't undo the cancel.
    assert (
        push(hub, "phone", rec("sales", sale, status="paid", total_cents=650)).json()["ignored"]
        == 1
    )

    rows = pull(hub, "till")["records"]
    assert len(rows) == 1 and rows[0]["payload"]["status"] == "cancelled"
    assert rows[0]["device_id"] == hub["till"]["device_id"]


def test_master_data_last_arrival_wins(hub):
    product = new_uuid()
    push(hub, "till", rec("products", product, name="Bulb 9W", price_cents=15000))
    push(hub, "phone", rec("products", product, name="Bulb 9W", price_cents=16000))
    # Exactly the same copy again changes nothing (no new seq).
    same = push(hub, "phone", rec("products", product, name="Bulb 9W", price_cents=16000)).json()
    assert same == {"accepted": 0, "ignored": 1, "seq": 2, "rejected": []}

    rows = pull(hub, "till")["records"]
    assert [r["payload"]["price_cents"] for r in rows] == [16000]
    assert rows[0]["seq"] == 2


def test_shop_settings_use_a_fixed_key(hub):
    assert push(hub, "till", rec("shop_settings", "shop", name="Mama Njeri")).status_code == 200
    assert push(hub, "till", rec("products", "shop", name="x")).status_code == 400


# ---------------------------------------------------------------- pull


def test_pull_pages_with_a_cursor_and_sees_changes_again(hub):
    ids = [new_uuid() for _ in range(5)]
    push(hub, "till", *[rec("shift_logs", u, event="login") for u in ids])

    page1 = pull(hub, "phone", since=0, limit=2)
    assert [r["uuid"] for r in page1["records"]] == ids[:2]
    assert page1["next"] == 2 and page1["more"] is True
    page2 = pull(hub, "phone", since=page1["next"], limit=10)
    assert [r["uuid"] for r in page2["records"]] == ids[2:]
    assert page2["more"] is False
    assert pull(hub, "phone", since=page2["next"]) == {
        "records": [],
        "next": page2["next"],
        "more": False,
    }

    # A changed row comes back after the cursor with a new seq.
    product = new_uuid()
    push(hub, "till", rec("products", product, name="A"))
    cursor = pull(hub, "phone", since=page2["next"])["next"]
    push(hub, "till", rec("products", product, name="B"))
    later = pull(hub, "phone", since=cursor)["records"]
    assert [(r["uuid"], r["payload"]["name"]) for r in later] == [(product, "B")]


def test_shops_never_see_each_others_rows(hub):
    push(hub, "till", rec("products", new_uuid(), name="Mine"))
    assert pull(hub, "other")["records"] == []
    push(hub, "other", rec("products", new_uuid(), name="Theirs"))
    assert [r["payload"]["name"] for r in pull(hub, "phone")["records"]] == ["Mine"]


# ---------------------------------------------------------------- validation


@pytest.mark.parametrize(
    ("record", "status"),
    [
        (rec("receipts", new_uuid(), x=1), 400),
        (rec("products", "not-a-uuid", x=1), 400),
        (rec("products", new_uuid().upper(), x=1), 400),
        ({"entity": "products", "uuid": new_uuid(), "payload": [1]}, 400),
        (rec("sales", new_uuid(), total_cents=1), 400),
        (rec("products", new_uuid(), blob="x" * (sync.MAX_PAYLOAD_BYTES + 1)), 413),
    ],
)
def test_bad_records_are_refused(hub, record, status):
    assert push(hub, "till", record).status_code == status


def test_a_batch_is_all_or_nothing(hub):
    good = rec("products", new_uuid(), name="Good")
    r = push(hub, "till", good, rec("nope", new_uuid()))
    assert r.status_code == 400 and "record 1" in r.json()["detail"]
    assert pull(hub, "till")["records"] == []


def test_batches_are_capped(hub):
    many = [rec("shift_logs", new_uuid(), event="login") for _ in range(sync.MAX_BATCH + 1)]
    assert push(hub, "till", *many).status_code == 422  # pydantic max_length


# ---------------------------------------------------------------- migration


def test_v2_database_upgrades_to_v3_keeping_devices(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in (1, 2):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    shop_id, _ = create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    conn.execute(
        "INSERT INTO devices (shop_id, name, device_type, receipt_prefix, token_hash) "
        "VALUES (?, 'Phone', 'phone', 'PH1', 'h')",
        (shop_id,),
    )

    assert migrate(conn) >= 3
    row = conn.execute("SELECT name, self_registered FROM devices").fetchone()
    assert (row["name"], row["self_registered"]) == ("Phone", 0)
    assert conn.execute("SELECT COUNT(*) FROM sync_records").fetchone()[0] == 0
    conn.close()
