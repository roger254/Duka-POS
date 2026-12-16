import base64
import hashlib
import logging

import pytest
from fastapi.testclient import TestClient

from app import admin
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key
from app.main import HideCallbackSecret, create_app
from app.ncba import IPN_PATH, amount_to_cents, expected_hash, set_ipn_credentials
from app.payments import create_shop

PUBLIC = "https://hub.example.test"


@pytest.fixture
def hub(tmp_path):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(
        Settings(app_version="t", db_path=db_path, encryption_key=key, public_url=PUBLIC)
    )
    with TestClient(app) as client:
        conn = connect(db_path)
        vault = Vault(key)
        shop_id, _ = create_shop(conn, vault, "Mama Njeri Hardware")
        creds = set_ipn_credentials(conn, vault, shop_id, PUBLIC)
        yield {"client": client, "conn": conn, "vault": vault, "creds": creds, "shop_id": shop_id}
        conn.close()


def till_body(creds, **overrides) -> dict:
    """NCBA Till (880100) sample from NCBA's guide, signed with this shop's secret key."""
    body = {
        "TransType": "Pay Bill",
        "TransID": "RK91U5J2AD",
        "FTRef": "FTC231009BMZG",
        "TransTime": "20231109112200",
        "TransAmount": "2.0",
        "BusinessShortCode": "880100",
        "BillRefNumber": "000001",
        "Narrative": "Rent123",
        "Mobile": "254711111111",
        "name": "JOHN DOE",
        "Username": creds["username"],
        "Password": creds["password"],
    }
    body["Hash"] = expected_hash(creds["secret_key"], body)
    return body | overrides


def send(hub, body, url=None):
    return hub["client"].post(url or hub["creds"]["url"].removeprefix(PUBLIC), json=body)


def rows(hub):
    return hub["conn"].execute("SELECT * FROM received_payments").fetchall()


def test_hash_follows_ncbas_formula():
    body = {
        "TransType": "TILLNUMBER",
        "TransID": "RKH71L7YCD",
        "TransTime": "20231117103607",
        "TransAmount": "10.00",
        "BusinessShortCode": "488488",
        "BillRefNumber": "N/A",
        "Mobile": "254711111111",
        "name": "JOHN DOE",
    }
    joined = "key" + "TILLNUMBER" + "RKH71L7YCD" + "20231117103607" + "10.00" + "488488"
    joined += "N/A" + "254711111111" + "JOHN DOE" + "1"
    hexed = hashlib.sha256(joined.encode()).hexdigest()
    assert expected_hash("key", body) == base64.b64encode(hexed.encode()).decode()


@pytest.mark.parametrize(
    ("raw", "cents"),
    [("2.0", 200), ("10.00", 1000), ("150", 15000), (" 99.5 ", 9950), (1, 100)],
)
def test_amounts_become_cents(raw, cents):
    assert amount_to_cents(raw) == cents


@pytest.mark.parametrize("raw", ["0", "-5", "1.005", "abc", "", None, "NaN", "Infinity"])
def test_bad_amounts_are_refused(raw):
    assert amount_to_cents(raw) is None


def test_credentials_are_letters_and_digits_and_fit_ncbas_limit(hub):
    creds = hub["creds"]
    assert creds["url"].startswith(PUBLIC + IPN_PATH + "/")
    assert len(creds["secret_key"]) <= 50
    for value in (creds["username"], creds["password"], creds["secret_key"]):
        assert value.isalnum()


def test_a_good_notification_is_stored_once_in_cents(hub):
    body = till_body(hub["creds"])
    assert send(hub, body).json() == {"ResultCode": "0", "ResultDesc": "Accepted"}
    assert send(hub, body).json()["ResultCode"] == "0"  # NCBA retry: accepted, not doubled
    [row] = rows(hub)
    assert row["shop_id"] == hub["shop_id"]
    assert row["trans_id"] == "RK91U5J2AD"
    assert row["amount_cents"] == 200
    assert row["bill_ref"] == "000001" and row["narrative"] == "Rent123"
    assert row["payer_name"] == "JOHN DOE" and row["phone"] == "254711111111"
    assert row["hash_ok"] == 1


def test_secrets_are_not_stored_in_plain_text(hub):
    creds = hub["creds"]
    send(hub, till_body(creds))
    dump = "\n".join(hub["conn"].iterdump())
    assert creds["password"] not in dump
    assert creds["secret_key"] not in dump
    assert creds["url"].rsplit("/", 1)[1] not in dump


@pytest.mark.parametrize(
    "overrides",
    [{"Password": "wrong"}, {"Username": "someone"}, {"Password": None}],
)
def test_wrong_username_or_password_is_refused(hub, overrides):
    assert send(hub, till_body(hub["creds"], **overrides)).json()["ResultCode"] == "1"
    assert rows(hub) == []


def test_unknown_url_is_refused(hub):
    r = send(hub, till_body(hub["creds"]), url=IPN_PATH + "/ncba_not-a-real-secret")
    assert r.json()["ResultCode"] == "1"
    assert rows(hub) == []


def test_bad_hash_is_kept_but_flagged(hub, caplog):
    with caplog.at_level(logging.WARNING, logger="duka_hub.ncba"):
        r = send(hub, till_body(hub["creds"], Hash="bm90IHRoZSBoYXNo"))
    assert r.json()["ResultCode"] == "0"
    [row] = rows(hub)
    assert row["hash_ok"] == 0
    assert "Hash mismatch" in caplog.text
    assert hub["creds"]["secret_key"] not in caplog.text


@pytest.mark.parametrize(
    "overrides", [{"TransAmount": "0"}, {"TransAmount": "abc"}, {"TransID": ""}]
)
def test_unusable_payments_are_refused(hub, overrides):
    assert send(hub, till_body(hub["creds"], **overrides)).json()["ResultCode"] == "1"
    assert rows(hub) == []


def test_non_json_body_is_refused(hub):
    url = hub["creds"]["url"].removeprefix(PUBLIC)
    r = hub["client"].post(url, content=b"<xml/>", headers={"Content-Type": "application/xml"})
    assert r.json()["ResultCode"] == "1"


def test_new_credentials_replace_the_old_ones(hub):
    old = hub["creds"]
    new = set_ipn_credentials(hub["conn"], hub["vault"], hub["shop_id"], PUBLIC)
    assert send(hub, till_body(old)).json()["ResultCode"] == "1"
    assert (
        send(hub, till_body(new), url=new["url"].removeprefix(PUBLIC)).json()["ResultCode"] == "0"
    )
    assert hub["conn"].execute("SELECT COUNT(*) FROM ncba_configs").fetchone()[0] == 1


def test_access_log_hides_the_ncba_url_secret():
    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("1.2.3.4:0", "POST", IPN_PATH + "/ncba_s3cret-Value", "1.1", 200),
        None,
    )
    assert HideCallbackSecret().filter(record)
    line = record.getMessage()
    assert "s3cret" not in line and IPN_PATH + "/***" in line


def test_v5_database_upgrades_to_v6(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in range(1, 6):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 6
    assert conn.execute("SELECT COUNT(*) FROM received_payments").fetchone()[0] == 0
    assert conn.execute("SELECT COUNT(*) FROM shops").fetchone()[0] == 1
    conn.close()


def test_admin_ncba_ipn_prints_details_once(tmp_path, monkeypatch, capsys):
    db_path = str(tmp_path / "hub.sqlite3")
    monkeypatch.setenv("HUB_DB_PATH", db_path)
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", new_encryption_key())
    monkeypatch.setenv("HUB_PUBLIC_URL", PUBLIC)
    assert admin.main(["create-shop", "Duka"]) == 0
    capsys.readouterr()
    assert admin.main(["ncba-ipn", "1"]) == 0
    out = capsys.readouterr().out
    assert f"Endpoint/URL: {PUBLIC}{IPN_PATH}/ncba_" in out
    assert "Secret Key:" in out and "Password:" in out
    assert admin.main(["ncba-ipn", "99"]) == 2


def test_admin_ncba_ipn_needs_an_https_public_url(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("HUB_DB_PATH", str(tmp_path / "hub.sqlite3"))
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", new_encryption_key())
    monkeypatch.delenv("HUB_PUBLIC_URL", raising=False)
    assert admin.main(["ncba-ipn", "1"]) == 2
    assert "HUB_PUBLIC_URL" in capsys.readouterr().err
