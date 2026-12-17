import pytest

from app import billing
from app.keys import Vault, new_encryption_key
from app.payments import create_shop
from tests.test_admin_web import csrf_of, hub, log_in  # noqa: F401 - pytest fixture


@pytest.fixture
def busy_shop(hub):  # noqa: F811
    """A shop with a key, a linked till, an invite and a synced record."""
    conn, client = hub["conn"], hub["client"]
    shop_id, key = create_shop(conn, Vault(new_encryption_key()), "Test Duka")
    auth = {"X-Api-Key": key}
    device = client.post("/v1/devices/self", json={"device_name": "Till"}, headers=auth).json()
    client.post("/v1/invites", json={"staff_name": "Brian", "device_type": "phone"}, headers=auth)
    device_id = conn.execute("SELECT id FROM devices WHERE shop_id = ?", (shop_id,)).fetchone()[0]
    conn.execute(
        """INSERT INTO sync_records (shop_id, entity, uuid, payload, seq, device_id)
           VALUES (?, 'products', 'u1', '{}', 1, ?)""",
        (shop_id, device_id),
    )
    log_in(hub)
    return {"id": shop_id, "key": key, "token": device["device_token"]}


def post(hub, url, **data):  # noqa: F811
    return hub["client"].post(url, data={"csrf": csrf_of(hub), **data})


def count(conn, table, shop_id):
    sql = f"SELECT COUNT(*) FROM {table} WHERE shop_id = ?"  # noqa: S608 - test's own names
    return conn.execute(sql, (shop_id,)).fetchone()[0]


def test_close_stops_the_key_and_devices_then_reopen(hub, busy_shop):  # noqa: F811
    client, sid = hub["client"], busy_shop["id"]
    assert post(hub, f"/admin/shops/{sid}/close").status_code == 303
    assert client.get("/v1/shop", headers={"X-Api-Key": busy_shop["key"]}).status_code == 401
    pull = client.get("/v1/sync/pull", headers={"X-Device-Token": busy_shop["token"]})
    assert pull.status_code == 401
    page = client.get(f"/admin/shops/{sid}").text
    assert "Closed" in page and "Reopen shop" in page
    assert ">closed<" in client.get("/admin/shops").text

    assert post(hub, f"/admin/shops/{sid}/reopen").status_code == 303
    assert client.get("/v1/shop", headers={"X-Api-Key": busy_shop["key"]}).status_code == 200
    actions = [r[0] for r in hub["conn"].execute("SELECT action FROM admin_audit")]
    assert "close_shop" in actions and "reopen_shop" in actions


def test_delete_needs_the_exact_name(hub, busy_shop):  # noqa: F811
    sid = busy_shop["id"]
    r = post(hub, f"/admin/shops/{sid}/delete", confirm="test duka")
    assert r.status_code == 200 and "exactly" in r.text
    assert count(hub["conn"], "devices", sid) == 1


def test_delete_removes_the_shop_and_everything_it_synced(hub, busy_shop):  # noqa: F811
    conn, sid = hub["conn"], busy_shop["id"]
    r = hub["client"].post(
        f"/admin/shops/{sid}/delete",
        data={"confirm": "Test Duka"},
        headers={"HX-Request": "true", "X-CSRF-Token": csrf_of(hub)},
    )
    assert r.status_code == 204 and r.headers["HX-Redirect"] == "/admin/shops"
    assert conn.execute("SELECT COUNT(*) FROM shops WHERE id = ?", (sid,)).fetchone()[0] == 0
    for table in ("devices", "invites", "sync_records", "subscriptions"):
        assert count(conn, table, sid) == 0, table
    # The audit log keeps what was deleted.
    detail = conn.execute("SELECT detail FROM admin_audit WHERE action = 'delete_shop'").fetchone()[
        0
    ]
    assert detail == f"#{sid} Test Duka"
    assert hub["client"].get(f"/admin/shops/{sid}").status_code == 404


def test_shops_with_payments_can_only_be_closed(hub, busy_shop):  # noqa: F811
    conn, sid = hub["conn"], busy_shop["id"]
    billing.extend(conn, sid, source="admin", reference="t-1", days=30)
    assert "can't be deleted" in hub["client"].get(f"/admin/shops/{sid}").text
    r = post(hub, f"/admin/shops/{sid}/delete", confirm="Test Duka")
    assert "payment records" in r.text
    assert count(conn, "subscription_payments", sid) == 1


def test_shop_actions_need_csrf(hub, busy_shop):  # noqa: F811
    sid = busy_shop["id"]
    for action in ("close", "reopen", "delete"):
        r = hub["client"].post(f"/admin/shops/{sid}/{action}", data={"confirm": "Test Duka"})
        assert r.status_code == 403, action
    assert hub["conn"].execute("SELECT active FROM shops WHERE id = ?", (sid,)).fetchone()[0] == 1
