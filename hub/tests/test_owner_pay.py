import re
from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient

from app import billing, owner_auth
from app.config import Settings
from app.daraja import DarajaClient
from app.db import connect
from app.keys import Vault, new_encryption_key
from app.main import create_app
from app.payments import create_shop
from tests.fake_daraja import FakeSafaricom, callback_body
from tests.test_email_signup import Outbox

PUBLIC = "https://hub.example.test"
SECRET = "billing-callback-secret-for-tests"
CHECKOUT = "ws_CO_191220191020363925"
OWNER = "amina@example.com"


@pytest.fixture
def site(tmp_path):
    db_path = str(tmp_path / "hub.sqlite3")
    outbox = Outbox()
    safaricom = FakeSafaricom()
    settings = Settings(
        app_version="t",
        db_path=db_path,
        encryption_key=new_encryption_key(),
        public_url=PUBLIC,
        billing_mpesa_shortcode="174379",
        billing_mpesa_consumer_key="bck",
        billing_mpesa_consumer_secret="bcs",
        billing_mpesa_passkey="bpk",
        billing_callback_secret=SECRET,
    )
    daraja = DarajaClient(
        http=safaricom.client(), now=lambda: datetime(2026, 12, 17, 7, 0, tzinfo=UTC)
    )
    app = create_app(settings, daraja=daraja, mail=outbox)
    # https, so the Secure session cookie is sent back.
    with TestClient(app, base_url="https://testserver") as client:
        conn = connect(db_path)
        vault = Vault(settings.encryption_key)
        shop_id, _ = create_shop(conn, vault, "Mama Njeri Hardware")
        other_id, _ = create_shop(conn, vault, "Someone else's shop")
        conn.execute(
            "UPDATE shops SET owner_email = ? WHERE id = ?", ("Amina@Example.com", shop_id)
        )
        conn.execute("UPDATE shops SET owner_email = 'other@example.com' WHERE id = ?", (other_id,))
        conn.execute("UPDATE plans SET price_cents = 150000 WHERE code = 'monthly'")
        billing.start_trial(conn, shop_id)
        yield {
            "client": client,
            "conn": conn,
            "outbox": outbox,
            "shop_id": shop_id,
            "other_id": other_id,
        }
        conn.close()


def sign_in(site, email=OWNER) -> str:
    """Signs in and returns the CSRF token from the shops page."""
    c = site["client"]
    assert c.post("/pay/code", data={"email": email}).status_code == 200
    code = re.search(r"\b(\d{6})\b", site["outbox"].sent[-1][1]).group(1)
    r = c.post("/pay/login", data={"email": email, "code": code}, follow_redirects=False)
    assert (r.status_code, r.headers["location"]) == (303, "/pay/shops")
    page = c.get("/pay/shops")
    assert page.status_code == 200
    return re.search(r'name="csrf" value="([^"]+)"', page.text).group(1)


def test_owner_signs_in_with_an_email_code_and_sees_plans(site):
    c = site["client"]
    assert c.get("/pay/shops", follow_redirects=False).headers["location"] == "/pay"
    sign_in(site)
    page = c.get("/pay/shops").text
    assert "Mama Njeri Hardware" in page
    assert "Someone else" not in page
    assert "KES 1,500.00 a month" in page
    assert c.get("/pay/shops").headers["Content-Security-Policy"].startswith("default-src 'self'")


def test_unknown_email_gets_the_same_answer_and_no_email(site):
    r = site["client"].post("/pay/code", data={"email": "stranger@example.com"})
    assert r.status_code == 200 and 'id="pay-sent"' in r.text
    assert site["outbox"].sent == []


def test_wrong_and_expired_codes(site):
    c = site["client"]
    c.post("/pay/code", data={"email": OWNER})
    r = c.post("/pay/login", data={"email": OWNER, "code": "000000"}, follow_redirects=False)
    assert r.status_code == 400 and "That code is wrong" in r.text
    for _ in range(owner_auth.MAX_ATTEMPTS):
        c.post("/pay/login", data={"email": OWNER, "code": "000000"})
    real = re.search(r"\b(\d{6})\b", site["outbox"].sent[-1][1]).group(1)
    r = c.post("/pay/login", data={"email": OWNER, "code": real}, follow_redirects=False)
    assert r.status_code == 429  # locked after too many wrong tries


def test_pay_by_mpesa_from_the_website_extends_the_subscription(site):
    c = site["client"]
    csrf = sign_in(site)
    shop = site["shop_id"]
    before = billing.status(site["conn"], shop)["paid_until"]

    assert (
        c.post(
            f"/pay/shops/{shop}/stk", data={"plan": "monthly", "phone": "0712345678"}
        ).status_code
        == 403
    )
    r = c.post(
        f"/pay/shops/{shop}/stk", data={"plan": "monthly", "phone": "0712345678", "csrf": csrf}
    )
    assert f'id="pay-status-{shop}"' in r.text and "KES 1,500" in r.text
    request_id = re.search(rf"/pay/shops/{shop}/stk/(\d+)", r.text).group(1)

    c.post(f"/v1/billing/callback/{SECRET}", json=callback_body(CHECKOUT, 0, amount=1500))
    done = c.get(
        f"/pay/shops/{shop}/stk/{request_id}", headers={"HX-Trigger": f"pay-status-{shop}"}
    )
    assert "Paid, thank you" in done.text and "NLJ7RT61SV" in done.text
    assert billing.status(site["conn"], shop)["paid_until"] > before


def test_cannot_pay_for_or_read_another_owners_shop(site):
    c = site["client"]
    csrf = sign_in(site)
    other = site["other_id"]
    r = c.post(
        f"/pay/shops/{other}/stk", data={"plan": "monthly", "phone": "0712345678", "csrf": csrf}
    )
    assert r.status_code == 404
    assert c.get(f"/pay/shops/{other}/stk/1").status_code == 404


def test_errors_come_back_as_a_message(site):
    csrf = sign_in(site)
    r = site["client"].post(
        f"/pay/shops/{site['shop_id']}/stk",
        data={"plan": "monthly", "phone": "0812345678", "csrf": csrf},
    )
    assert r.status_code == 200 and "Safaricom number" in r.text


def test_sign_out_ends_the_session(site):
    c = site["client"]
    csrf = sign_in(site)
    c.post("/pay/logout", data={"csrf": csrf})
    assert c.get("/pay/shops", follow_redirects=False).status_code == 303
