import base64
from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.daraja import DarajaClient, normalise_phone
from app.db import LATEST_VERSION, connect, migrate
from app.keys import Vault, new_encryption_key, token_hash
from app.main import create_app
from app.payments import create_shop, set_daraja
from tests.fake_daraja import FakeSafaricom, callback_body

PUBLIC = "https://hub.example.test"


@pytest.fixture
def hub(tmp_path):
    """A Hub on a temp database, a fake Safaricom, and one shop with M-Pesa set up."""
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    safaricom = FakeSafaricom()

    def fixed_now():
        return datetime(2026, 12, 14, 7, 30, 5, tzinfo=UTC)  # 10:30:05 in Nairobi

    daraja = DarajaClient(http=safaricom.client(), now=fixed_now)
    app = create_app(
        Settings(app_version="9.9.9-test", db_path=db_path, encryption_key=key, public_url=PUBLIC),
        daraja=daraja,
    )
    with TestClient(app) as client:  # `with` runs startup (migrations)
        conn = connect(db_path)
        vault = Vault(key)
        shop_id, api_key = create_shop(conn, vault, "Mama Njeri Hardware")
        set_daraja(
            conn,
            vault,
            shop_id,
            environment="sandbox",
            account_type="paybill",
            shortcode="174379",
            party_b="174379",
            consumer_key="ck",
            consumer_secret="cs",
            passkey="pk",
        )
        secret = vault.open(conn.execute("SELECT callback_secret_enc FROM shops").fetchone()[0])
        yield {
            "client": client,
            "conn": conn,
            "vault": vault,
            "safaricom": safaricom,
            "api_key": api_key,
            "shop_id": shop_id,
            "secret": secret,
            "headers": {"X-Api-Key": api_key},
        }
        conn.close()


def push(hub, **overrides):
    body = {"sale_ref": "S-42", "amount": 650, "phone": "0712 345678"} | overrides
    return hub["client"].post("/v1/payments/stk", json=body, headers=hub["headers"])


# ---------------------------------------------------------------- database


def test_migrations_bring_a_new_file_to_latest(tmp_path):
    conn = connect(str(tmp_path / "x.sqlite3"))
    assert migrate(conn) == LATEST_VERSION
    assert conn.execute("PRAGMA user_version").fetchone()[0] == LATEST_VERSION
    assert migrate(conn) == LATEST_VERSION  # running again is harmless


def test_secrets_are_not_stored_in_plain_text(hub):
    conn = hub["conn"]
    shop = conn.execute("SELECT * FROM shops").fetchone()
    assert shop["api_key_hash"] == token_hash(hub["api_key"])
    assert hub["api_key"] not in str(dict(shop))
    cfg = dict(conn.execute("SELECT * FROM daraja_configs").fetchone())
    for plain in ("ck", "cs", "pk"):
        assert plain not in (
            cfg["consumer_key_enc"],
            cfg["consumer_secret_enc"],
            cfg["passkey_enc"],
        )
    assert hub["vault"].open(cfg["passkey_enc"]) == "pk"


# ---------------------------------------------------------------- auth


def test_payment_endpoints_need_the_shop_api_key(hub):
    c = hub["client"]
    assert (
        c.post(
            "/v1/payments/stk", json={"sale_ref": "a", "amount": 1, "phone": "0712345678"}
        ).status_code
        == 401
    )
    assert c.get("/v1/payments/stk/1", headers={"X-Api-Key": "dk_wrong"}).status_code == 401
    me = c.get("/v1/shop", headers=hub["headers"]).json()
    assert me == {"shop_id": hub["shop_id"], "name": "Mama Njeri Hardware", "mpesa_ready": True}


def test_a_shop_cannot_read_another_shops_payment(hub):
    assert push(hub).status_code == 201
    _, other_key = create_shop(hub["conn"], hub["vault"], "Other Duka")
    r = hub["client"].get("/v1/payments/stk/1", headers={"X-Api-Key": other_key})
    assert r.status_code == 404


# ---------------------------------------------------------------- STK push


def test_stk_push_sends_the_right_request_and_returns_pending(hub):
    r = push(hub)
    assert r.status_code == 201
    out = r.json()
    assert (out["status"], out["amount"], out["phone"], out["sale_ref"]) == (
        "pending",
        650,
        "254712345678",
        "S-42",
    )
    assert out["customer_message"].startswith("Success")

    sent = hub["safaricom"].last_json("/mpesa/stkpush/v1/processrequest")
    assert sent["Timestamp"] == "20261214103005"  # Nairobi time
    assert base64.b64decode(sent["Password"]).decode() == "174379pk20261214103005"
    assert sent["TransactionType"] == "CustomerPayBillOnline"
    assert (sent["Amount"], sent["PartyA"], sent["PartyB"], sent["PhoneNumber"]) == (
        650,
        "254712345678",
        "174379",
        "254712345678",
    )
    assert sent["CallBackURL"] == f"{PUBLIC}/v1/payments/callback/{hub['secret']}"
    assert "mpesa" not in sent["CallBackURL"].lower()
    # Nothing secret is returned to the till.
    assert hub["secret"] not in r.text and "pk" not in out.values()


def test_till_accounts_use_buy_goods_and_the_till_number(hub):
    set_daraja(
        hub["conn"],
        hub["vault"],
        hub["shop_id"],
        environment="sandbox",
        account_type="till",
        shortcode="174379",
        party_b="5123456",
        consumer_key="ck",
        consumer_secret="cs",
        passkey="pk",
    )
    push(hub)
    sent = hub["safaricom"].last_json("/mpesa/stkpush/v1/processrequest")
    assert (sent["TransactionType"], sent["PartyB"]) == ("CustomerBuyGoodsOnline", "5123456")


def test_bad_phone_amount_and_daraja_refusal_give_clear_messages(hub):
    assert push(hub, phone="0812 345678").status_code == 400
    assert "Safaricom number" in push(hub, phone="12345678901").json()["detail"]
    assert push(hub, amount=250_001).status_code == 400
    hub["safaricom"].stk_response = (
        400,
        {"errorCode": "400.002.02", "errorMessage": "Bad Request - Invalid PhoneNumber"},
    )
    r = push(hub)
    assert (r.status_code, r.json()["detail"]) == (502, "Bad Request - Invalid PhoneNumber")


def test_the_login_token_is_reused(hub):
    push(hub)
    push(hub, sale_ref="S-43")
    assert hub["safaricom"].token_calls == 1


# ---------------------------------------------------------------- callback + status


def test_successful_callback_marks_the_request_paid(hub):
    request_id = push(hub).json()["request_id"]
    r = hub["client"].post(
        f"/v1/payments/callback/{hub['secret']}", json=callback_body("ws_CO_191220191020363925", 0)
    )
    assert r.json() == {"ResultCode": 0, "ResultDesc": "Accepted"}
    status = hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["mpesa_receipt"], status["paid_amount"]) == (
        "paid",
        "NLJ7RT61SV",
        650,
    )


def test_cancelled_callback_and_repeated_callbacks(hub):
    request_id = push(hub).json()["request_id"]
    url = f"/v1/payments/callback/{hub['secret']}"
    hub["client"].post(url, json=callback_body("ws_CO_191220191020363925", 1032))
    # A late "success" for the same request must not overwrite the final answer.
    hub["client"].post(url, json=callback_body("ws_CO_191220191020363925", 0))
    status = hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["result_code"]) == ("cancelled", 1032)


def test_unknown_callbacks_are_kept_and_wrong_secrets_ignored(hub):
    c = hub["client"]
    assert (
        c.post(
            f"/v1/payments/callback/{hub['secret']}", json=callback_body("ws_CO_unknown", 0)
        ).status_code
        == 200
    )
    assert (
        c.post("/v1/payments/callback/cb_not_a_shop", json=callback_body("ws_CO_x", 0)).status_code
        == 200
    )
    assert c.post(f"/v1/payments/callback/{hub['secret']}", content=b"not json").status_code == 200
    rows = hub["conn"].execute("SELECT checkout_request_id FROM unmatched_payments").fetchall()
    assert [r[0] for r in rows] == ["ws_CO_unknown", None]  # wrong-secret call stored nothing


def test_status_asks_safaricom_when_no_callback_arrives(hub):
    request_id = push(hub).json()["request_id"]

    def get():
        return hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()

    assert get()["status"] == "pending"  # too early to ask
    hub["conn"].execute("UPDATE stk_requests SET created_at = '2026-01-01T00:00:00Z'")
    assert get()["status"] == "pending"  # Safaricom: still processing
    hub["safaricom"].query_response = (
        200,
        {"ResultCode": "0", "ResultDesc": "The service request is processed successfully."},
    )
    assert get()["status"] == "paid"


# ---------------------------------------------------------------- helpers


@pytest.mark.parametrize(
    "raw, expected",
    [
        ("0712345678", "254712345678"),
        ("0112 345 678", "254112345678"),
        ("+254 712 345678", "254712345678"),
        ("712345678", "254712345678"),
        ("0812345678", None),
        ("07123", None),
    ],
)
def test_phone_numbers_are_normalised(raw, expected):
    assert normalise_phone(raw) == expected


def test_late_callback_fills_receipt_after_query_settled_it(hub):
    # Seen live in the sandbox 2026-12-14: the query answered first, with no receipt.
    request_id = push(hub).json()["request_id"]
    hub["conn"].execute("UPDATE stk_requests SET created_at = '2026-01-01T00:00:00Z'")
    hub["safaricom"].query_response = (200, {"ResultCode": "0", "ResultDesc": "ok"})
    url = f"/v1/payments/stk/{request_id}"
    first = hub["client"].get(url, headers=hub["headers"]).json()
    assert (first["status"], first["mpesa_receipt"]) == ("paid", None)

    callback = f"/v1/payments/callback/{hub['secret']}"
    hub["client"].post(callback, json=callback_body("ws_CO_191220191020363925", 0))
    later = hub["client"].get(url, headers=hub["headers"]).json()
    assert (later["status"], later["mpesa_receipt"], later["paid_amount"]) == (
        "paid",
        "NLJ7RT61SV",
        650,
    )


def test_conflicting_late_callback_is_kept_not_applied(hub):
    request_id = push(hub).json()["request_id"]
    callback = f"/v1/payments/callback/{hub['secret']}"
    hub["client"].post(callback, json=callback_body("ws_CO_191220191020363925", 1032))
    hub["client"].post(callback, json=callback_body("ws_CO_191220191020363925", 0))
    status = hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()
    assert (status["status"], status["mpesa_receipt"]) == ("cancelled", None)
    kept = hub["conn"].execute("SELECT checkout_request_id FROM unmatched_payments").fetchall()
    assert [r[0] for r in kept] == ["ws_CO_191220191020363925"]


def test_access_log_never_shows_the_callback_secret():
    import logging

    from app.main import HideCallbackSecret

    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("1.2.3.4:0", "POST", "/v1/payments/callback/cb_s3cret-Value_1", "1.1", 200),
        None,
    )
    assert HideCallbackSecret().filter(record)
    line = record.getMessage()
    assert "cb_s3cret" not in line and "/v1/payments/callback/***" in line


def test_rotated_callback_secret_rejects_old_url_and_accepts_new(hub):
    from app.payments import rotate_callback_secret

    old_secret = hub["secret"]
    assert rotate_callback_secret(hub["conn"], hub["vault"], hub["shop_id"])
    new_secret = hub["vault"].open(
        hub["conn"]
        .execute("SELECT callback_secret_enc FROM shops WHERE id = ?", (hub["shop_id"],))
        .fetchone()[0]
    )
    assert new_secret != old_secret

    request_id = push(hub).json()["request_id"]
    sent = hub["safaricom"].last_json("/mpesa/stkpush/v1/processrequest")
    assert sent["CallBackURL"].endswith(f"/v1/payments/callback/{new_secret}")

    # Old leaked secret is ignored (not even kept as unmatched).
    hub["client"].post(
        f"/v1/payments/callback/{old_secret}", json=callback_body("ws_CO_191220191020363925", 0)
    )
    status = hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()
    assert status["status"] == "pending"

    # New secret settles the payment.
    hub["client"].post(
        f"/v1/payments/callback/{new_secret}", json=callback_body("ws_CO_191220191020363925", 0)
    )
    status = hub["client"].get(f"/v1/payments/stk/{request_id}", headers=hub["headers"]).json()
    assert status["status"] == "paid"
