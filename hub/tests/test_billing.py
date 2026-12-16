from datetime import UTC, datetime, timedelta

import pytest
from fastapi.testclient import TestClient

from app import admin, billing
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.devices import Devices
from app.keys import Vault, new_encryption_key
from app.main import create_app
from app.payments import create_shop

T0 = datetime(2027, 1, 31, 9, 0, 0, tzinfo=UTC)


@pytest.fixture
def conn(tmp_path):
    c = connect(str(tmp_path / "hub.sqlite3"))
    migrate(c)
    yield c
    c.close()


@pytest.fixture
def shop(conn):
    shop_id, _ = create_shop(conn, Vault(new_encryption_key()), "Duka")
    return shop_id


# ------------------------------------------------------------------ dates


@pytest.mark.parametrize(
    ("start", "months", "expected"),
    [
        (datetime(2027, 1, 31, tzinfo=UTC), 1, datetime(2027, 2, 28, tzinfo=UTC)),
        (datetime(2028, 1, 31, tzinfo=UTC), 1, datetime(2028, 2, 29, tzinfo=UTC)),
        (datetime(2027, 12, 15, tzinfo=UTC), 1, datetime(2028, 1, 15, tzinfo=UTC)),
        (datetime(2028, 2, 29, tzinfo=UTC), 12, datetime(2029, 2, 28, tzinfo=UTC)),
    ],
)
def test_add_months_keeps_the_day_or_uses_the_last_day(start, months, expected):
    assert billing.add_months(start, months) == expected


# ------------------------------------------------------------------ status


def test_new_shop_gets_a_trial_from_the_setting(conn, shop):
    billing.set_setting(conn, "trial_days", 14)
    s = billing.status(conn, shop, T0)
    assert s["status"] == "trial" and s["on_trial"]
    assert s["paid_until"] == billing.iso(T0 + timedelta(days=14))
    assert s["max_devices"] == 3 and not s["read_only"]


def test_status_moves_from_trial_to_grace_to_expired(conn, shop):
    billing.status(conn, shop, T0)  # trial: 30 days
    assert billing.status(conn, shop, T0 + timedelta(days=31))["status"] == "grace"
    late = billing.status(conn, shop, T0 + timedelta(days=38))
    assert late["status"] == "expired" and late["read_only"]


def test_paying_a_plan_ends_the_trial_and_adds_a_month_after_it(conn, shop):
    conn.execute("UPDATE plans SET max_devices = 5 WHERE code = 'monthly'")
    billing.status(conn, shop, T0)
    s = billing.extend(
        conn,
        shop,
        source="mpesa",
        reference="RKH7KICX13",
        amount_cents=100000,
        plan_code="monthly",
        now=T0,
    )
    # Paid early: the month starts when the trial ends, so no trial days are lost.
    trial_end = T0 + timedelta(days=30)
    assert s["paid_until"] == billing.iso(billing.add_months(trial_end, 1))
    assert s["status"] == "active" and not s["on_trial"]
    assert s["plan"] == "monthly" and s["max_devices"] == 5


def test_paying_after_expiry_starts_from_today(conn, shop):
    billing.status(conn, shop, T0)
    later = T0 + timedelta(days=90)
    s = billing.extend(conn, shop, source="mpesa", reference="R1", plan_code="yearly", now=later)
    assert s["paid_until"] == billing.iso(billing.add_months(later, 12))


def test_a_repeated_payment_notice_extends_only_once(conn, shop):
    first = billing.extend(conn, shop, source="mpesa", reference="R1", plan_code="monthly", now=T0)
    again = billing.extend(conn, shop, source="mpesa", reference="R1", plan_code="monthly", now=T0)
    assert again["paid_until"] == first["paid_until"]
    n = conn.execute("SELECT COUNT(*) FROM subscription_payments").fetchone()[0]
    assert n == 1


def test_free_days_during_trial_keep_it_a_trial(conn, shop):
    billing.status(conn, shop, T0)
    s = billing.extend(conn, shop, source="admin", reference="a1", days=10, now=T0)
    assert s["on_trial"]
    assert s["paid_until"] == billing.iso(T0 + timedelta(days=40))


def test_suspended_shop_is_read_only_until_resumed(conn, shop):
    billing.set_suspended(conn, shop, True)
    assert billing.status(conn, shop)["status"] == "suspended"
    assert billing.status(conn, shop)["read_only"]
    billing.set_suspended(conn, shop, False)
    assert billing.status(conn, shop)["status"] == "trial"


@pytest.mark.parametrize(
    "kwargs",
    [
        {"source": "bitcoin", "reference": "x", "days": 1},
        {"source": "admin", "reference": "", "days": 1},
        {"source": "admin", "reference": "x"},
        {"source": "admin", "reference": "x", "days": 1, "plan_code": "monthly"},
        {"source": "admin", "reference": "x", "days": 0},
        {"source": "mpesa", "reference": "x", "plan_code": "gold"},
    ],
)
def test_bad_extensions_are_refused_and_change_nothing(conn, shop, kwargs):
    before = billing.status(conn, shop, T0)
    with pytest.raises(billing.BillingError):
        billing.extend(conn, shop, now=T0, **kwargs)
    assert billing.status(conn, shop, T0) == before
    assert conn.execute("SELECT COUNT(*) FROM subscription_payments").fetchone()[0] == 0


# ------------------------------------------------------------------ licences


def test_licence_is_signed_and_tampering_is_detected(conn, shop):
    private, public = billing.new_licence_keypair()
    signer = billing.LicenceSigner(private)
    assert signer.public_key_b64() == public
    token = signer.sign(billing.status(conn, shop, T0), now=T0)
    payload = billing.verify_licence(token, public)
    assert payload["shop"] == shop and payload["status"] == "trial"
    assert payload["issued_at"] == billing.iso(T0)

    body, sig = token.split(".")
    forged = billing._b64(billing._unb64(body).replace(b'"trial"', b'"active"'))
    assert billing.verify_licence(forged + "." + sig, public) is None
    _, other_public = billing.new_licence_keypair()
    assert billing.verify_licence(token, other_public) is None
    assert billing.verify_licence("not-a-token", public) is None


def test_bad_signing_key_is_a_clear_error():
    with pytest.raises(RuntimeError, match="HUB_LICENCE_SIGNING_KEY"):
        billing.LicenceSigner("bm90IGEga2V5")


# ------------------------------------------------------------------ endpoints


def make_hub(tmp_path, signing_key: str = ""):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(
        Settings(
            app_version="t", db_path=db_path, encryption_key=key, licence_signing_key=signing_key
        )
    )
    return app, db_path, Vault(key)


def test_till_and_linked_device_get_the_same_signed_licence(tmp_path):
    private, public = billing.new_licence_keypair()
    app, db_path, vault = make_hub(tmp_path, private)
    with TestClient(app) as client:
        conn = connect(db_path)
        shop_id, api_key = create_shop(conn, vault, "Duka")
        till = client.get("/v1/licence", headers={"X-Api-Key": api_key})
        assert till.status_code == 200
        body = till.json()
        assert body["status"] == "trial"
        assert billing.verify_licence(body["token"], public)["shop"] == shop_id

        token = Devices(conn, "").register_self(shop_id, device_name="Back till")["device_token"]
        dev = client.get("/v1/device/licence", headers={"X-Device-Token": token})
        assert dev.status_code == 200
        assert billing.verify_licence(dev.json()["token"], public)["shop"] == shop_id

        assert client.get("/v1/licence").status_code == 401
        conn.close()


def test_licence_endpoint_says_when_not_set_up(tmp_path):
    app, db_path, vault = make_hub(tmp_path)
    with TestClient(app) as client:
        conn = connect(db_path)
        _, api_key = create_shop(conn, vault, "Duka")
        r = client.get("/v1/licence", headers={"X-Api-Key": api_key})
        assert r.status_code == 503
        conn.close()


# ------------------------------------------------------------------ upgrade + admin


def test_v6_database_upgrades_to_v7_and_old_shops_get_a_trial(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in range(1, 7):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    shop_id, _ = create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 7
    assert billing.status(conn, shop_id)["status"] == "trial"
    plans = [r[0] for r in conn.execute("SELECT code FROM plans ORDER BY id")]
    assert plans == ["monthly", "yearly"]
    conn.close()


def test_admin_licence_key_extend_suspend(tmp_path, monkeypatch, capsys):
    assert admin.main(["new-licence-key"]) == 0
    lines = capsys.readouterr().out.splitlines()
    billing.LicenceSigner(lines[1])  # the printed private key is usable

    monkeypatch.setenv("HUB_DB_PATH", str(tmp_path / "hub.sqlite3"))
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", new_encryption_key())
    assert admin.main(["create-shop", "Duka"]) == 0
    capsys.readouterr()
    assert admin.main(["extend", "1", "--days", "15", "--note", "launch"]) == 0
    assert "Shop 1: trial" in capsys.readouterr().out
    assert admin.main(["suspend", "1"]) == 0
    assert "suspended" in capsys.readouterr().out
    assert admin.main(["resume", "1"]) == 0
    assert admin.main(["subscription", "9"]) == 2
    assert admin.main(["extend", "1", "--days", "0"]) == 2
