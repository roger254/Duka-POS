import logging
from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient

from app import billing
from app.config import Settings
from app.daraja import DarajaClient
from app.db import connect
from app.keys import Vault, new_encryption_key
from app.main import HideCallbackSecret, create_app
from app.payments import create_shop
from tests.fake_daraja import FakeSafaricom, callback_body

PUBLIC = "https://hub.example.test"
SECRET = "billing-callback-secret-for-tests"
CHECKOUT = "ws_CO_191220191020363925"


def make_hub(tmp_path, **billing_settings):
    db_path = str(tmp_path / "hub.sqlite3")
    safaricom = FakeSafaricom()
    daraja = DarajaClient(
        http=safaricom.client(), now=lambda: datetime(2026, 12, 17, 7, 0, tzinfo=UTC)
    )
    settings = Settings(
        app_version="9.9.9-test",
        db_path=db_path,
        encryption_key=new_encryption_key(),
        public_url=PUBLIC,
        **(
            {
                "billing_mpesa_shortcode": "174379",
                "billing_mpesa_consumer_key": "bck",
                "billing_mpesa_consumer_secret": "bcs",
                "billing_mpesa_passkey": "bpk",
                "billing_callback_secret": SECRET,
            }
            | billing_settings
        ),
    )
    return create_app(settings, daraja=daraja), db_path, settings, safaricom


@pytest.fixture
def hub(tmp_path):
    app, db_path, settings, safaricom = make_hub(tmp_path)
    with TestClient(app) as client:
        conn = connect(db_path)
        shop_id, api_key = create_shop(conn, Vault(settings.encryption_key), "Mama Njeri Hardware")
        billing.start_trial(conn, shop_id)
        conn.execute("UPDATE plans SET price_cents = 150000 WHERE code = 'monthly'")
        yield {
            "client": client,
            "conn": conn,
            "safaricom": safaricom,
            "shop_id": shop_id,
            "headers": {"X-Api-Key": api_key},
        }
        conn.close()


def pay(hub, **overrides):
    body = {"plan": "monthly", "phone": "0712 345678"} | overrides
    return hub["client"].post("/v1/billing/stk", json=body, headers=hub["headers"])


def paid_until(hub) -> str:
    return billing.status(hub["conn"], hub["shop_id"])["paid_until"]


def test_only_priced_active_plans_are_offered(hub):
    r = hub["client"].get("/v1/billing/plans", headers=hub["headers"]).json()
    assert r["mpesa"] is True
    assert [(p["code"], p["price"]) for p in r["plans"]] == [("monthly", 1500)]
    assert hub["client"].get("/v1/billing/plans").status_code == 401


def test_prompt_goes_to_duka_pos_account_for_the_plan_price(hub):
    r = pay(hub)
    assert r.status_code == 201
    assert (r.json()["status"], r.json()["amount"]) == ("pending", 1500)
    sent = hub["safaricom"].last_json("/mpesa/stkpush/v1/processrequest")
    assert (sent["Amount"], sent["BusinessShortCode"], sent["PartyB"]) == (1500, "174379", "174379")
    assert sent["CallBackURL"] == f"{PUBLIC}/v1/billing/callback/{SECRET}"
    assert sent["AccountReference"] == f"DUKA{hub['shop_id']}"


def test_paid_callback_extends_once_and_ends_the_trial(hub):
    before = paid_until(hub)
    request_id = pay(hub).json()["request_id"]
    url = f"/v1/billing/callback/{SECRET}"
    body = callback_body(CHECKOUT, 0, amount=1500)
    assert hub["client"].post(url, json=body).json() == {"ResultCode": 0, "ResultDesc": "Accepted"}
    hub["client"].post(url, json=body)  # Safaricom may repeat it
    status = hub["client"].get(f"/v1/billing/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["extended"], status["mpesa_receipt"]) == (
        "paid",
        True,
        "NLJ7RT61SV",
    )
    after = billing.status(hub["conn"], hub["shop_id"])
    assert (after["status"], after["plan"]) == ("active", "monthly")
    assert after["paid_until"] > before
    rows = (
        hub["conn"]
        .execute("SELECT source, amount_cents FROM subscription_payments WHERE source = 'mpesa'")
        .fetchall()
    )
    assert [tuple(r) for r in rows] == [("mpesa", 150000)]


def test_cancelled_short_or_forged_callbacks_change_nothing(hub):
    before = paid_until(hub)
    pay(hub)
    c = hub["client"]
    c.post("/v1/billing/callback/wrong-secret", json=callback_body(CHECKOUT, 0, amount=1500))
    assert paid_until(hub) == before
    c.post(f"/v1/billing/callback/{SECRET}", json=callback_body(CHECKOUT, 0, amount=100))
    assert paid_until(hub) == before  # paid less than the price: left for a person to check
    row = hub["conn"].execute("SELECT status, extended_at FROM subscription_stk").fetchone()
    assert tuple(row) == ("paid", None)


def test_cancelled_prompt(hub):
    before = paid_until(hub)
    request_id = pay(hub).json()["request_id"]
    hub["client"].post(f"/v1/billing/callback/{SECRET}", json=callback_body(CHECKOUT, 1032))
    status = hub["client"].get(f"/v1/billing/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["extended"]) == ("cancelled", False)
    assert paid_until(hub) == before


def test_status_query_settles_and_extends_when_no_callback_arrives(hub):
    request_id = pay(hub).json()["request_id"]
    hub["conn"].execute("UPDATE subscription_stk SET created_at = '2026-01-01T00:00:00Z'")
    hub["safaricom"].query_response = (200, {"ResultCode": "0", "ResultDesc": "ok"})
    status = hub["client"].get(f"/v1/billing/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["extended"]) == ("paid", True)
    # The callback that arrives later only fills in the receipt; no second extension.
    hub["client"].post(
        f"/v1/billing/callback/{SECRET}", json=callback_body(CHECKOUT, 0, amount=1500)
    )
    count = hub["conn"].execute("SELECT COUNT(*) FROM subscription_payments WHERE source = 'mpesa'")
    assert count.fetchone()[0] == 1
    receipt = hub["conn"].execute("SELECT mpesa_receipt FROM subscription_stk").fetchone()[0]
    assert receipt == "NLJ7RT61SV"


def test_bad_input_and_one_waiting_prompt_at_a_time(hub):
    assert pay(hub, phone="0812345678").status_code == 400  # not a Safaricom number
    assert pay(hub, plan="yearly").status_code == 404  # no price set
    assert pay(hub).status_code == 201
    assert pay(hub).status_code == 409


def test_a_shop_cannot_read_another_shops_prompt(hub):
    request_id = pay(hub).json()["request_id"]
    vault = Vault(new_encryption_key())
    _, other_key = create_shop(hub["conn"], vault, "Other shop")
    r = hub["client"].get(f"/v1/billing/stk/{request_id}", headers={"X-Api-Key": other_key})
    assert r.status_code == 404


def test_off_until_the_billing_account_is_configured(tmp_path):
    app, db_path, settings, _ = make_hub(tmp_path, billing_mpesa_passkey="")
    with TestClient(app) as client:
        conn = connect(db_path)
        _, api_key = create_shop(conn, Vault(settings.encryption_key), "Shop")
        conn.execute("UPDATE plans SET price_cents = 150000 WHERE code = 'monthly'")
        headers = {"X-Api-Key": api_key}
        assert client.get("/v1/billing/plans", headers=headers).json()["mpesa"] is False
        r = client.post(
            "/v1/billing/stk", json={"plan": "monthly", "phone": "0712345678"}, headers=headers
        )
        assert r.status_code == 503
        conn.close()


def test_access_log_hides_the_billing_callback_secret():
    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("1.2.3.4:5", "POST", f"/v1/billing/callback/{SECRET}", "1.1", 200),
        None,
    )
    HideCallbackSecret().filter(record)
    assert SECRET not in record.getMessage()
