"""Offline sales the owner checks and accepts (docs/Hub_Required_Plan.md, phase C)."""

# ruff: noqa: F811 - `hub` is the pytest fixture imported from test_sync

from datetime import UTC, datetime, timedelta

from app.db import LATEST_VERSION, connect, migrate
from tests.test_sync import hub, new_uuid, push, rec  # noqa: F401


def ago(**kw) -> str:
    return (datetime.now(UTC) - timedelta(**kw)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def offline(hub) -> dict:
    r = hub["client"].get("/v1/offline-sales", headers=hub["api"])
    assert r.status_code == 200, r.text
    return r.json()


def test_late_sales_are_listed_for_the_owner_with_their_details(hub):
    cashier = new_uuid()
    late, fresh = new_uuid(), new_uuid()
    push(
        hub,
        "till",
        rec("users", cashier, name="Brian", active=True),
        rec("sales", late, status="paid", total_cents=2500, receipt_number="TILL1-0007",
            user_uuid=cashier, created_at=ago(hours=3)),
        rec("sales", fresh, status="paid", total_cents=900, created_at=ago(minutes=1)),
    )  # fmt: skip
    listed = offline(hub)
    assert listed["count"] == 1
    [sale] = listed["sales"]
    assert sale["sale_uuid"] == late
    assert sale["receipt_number"] == "TILL1-0007" and sale["total_cents"] == 2500
    assert sale["cashier"] == "Brian" and sale["device"] == "Till"
    # A later status change (e.g. cancelled) shows in the list, without listing it twice.
    push(
        hub,
        "till",
        rec("sales", late, status="cancelled", total_cents=2500, created_at=ago(hours=3)),
    )
    assert offline(hub)["sales"][0]["status"] == "cancelled"
    assert offline(hub)["count"] == 1


def test_owner_accepts_one_or_all(hub):
    sales = [new_uuid() for _ in range(3)]
    push(hub, "phone", *[rec("sales", s, status="paid", created_at=ago(days=1)) for s in sales])
    r = hub["client"].post(
        "/v1/offline-sales/accept", json={"sale_uuids": [sales[0]]}, headers=hub["api"]
    )
    assert r.json() == {"accepted": 1, "count": 2}
    r = hub["client"].post("/v1/offline-sales/accept", json={"all": True}, headers=hub["api"])
    assert r.json() == {"accepted": 2, "count": 0}
    assert offline(hub)["sales"] == []
    # Nothing to accept is a mistake.
    r = hub["client"].post("/v1/offline-sales/accept", json={}, headers=hub["api"])
    assert r.status_code == 400


def test_only_the_shops_own_key_sees_its_offline_sales(hub):
    push(hub, "till", rec("sales", new_uuid(), status="paid", created_at=ago(days=1)))
    # A device token is not the owner's key.
    r = hub["client"].get("/v1/offline-sales", headers={"X-Device-Token": "nope"})
    assert r.status_code in (401, 403)
    # Another shop's till doesn't make sales appear here, and accepting can't reach them.
    push(hub, "other", rec("sales", new_uuid(), status="paid", created_at=ago(days=1)))
    assert offline(hub)["count"] == 1


def test_migration_v15_adds_offline_sales(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    migrate(conn)
    # Put the file back to the shape it had at v15: drop offline_sales and undo the
    # later v16 columns/table, so migrate() really runs the v15 and v16 steps again.
    conn.execute("DROP TABLE offline_sales")
    conn.execute("DROP TABLE app_policy")
    conn.execute("ALTER TABLE devices DROP COLUMN app_version")
    conn.execute("PRAGMA user_version = 14")
    assert migrate(conn) == LATEST_VERSION
    assert conn.execute("SELECT COUNT(*) FROM offline_sales").fetchone()[0] == 0
