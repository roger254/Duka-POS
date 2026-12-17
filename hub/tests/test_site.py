import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.db import connect
from app.keys import new_encryption_key
from app.main import create_app
from tests.test_email_signup import Outbox


def make_client(tmp_path, **extra):
    settings = Settings(
        app_version="t",
        db_path=str(tmp_path / "hub.sqlite3"),
        encryption_key=new_encryption_key(),
        **extra,
    )
    return TestClient(create_app(settings, mail=Outbox())), settings.db_path


@pytest.fixture
def site(tmp_path):
    client, db_path = make_client(tmp_path)
    with client:
        yield client, connect(db_path)


@pytest.mark.parametrize("path", ["/", "/pricing", "/download", "/terms"])
def test_public_pages_load_with_strict_headers(site, path):
    client, _ = site
    r = client.get(path)
    assert r.status_code == 200
    assert "Duka POS" in r.text
    assert "script-src 'self'" in r.headers["content-security-policy"]
    assert r.headers["x-frame-options"] == "DENY"
    assert "<script" not in r.text  # the public pages need no JavaScript


def test_home_shows_the_trial_length_from_settings(site):
    client, conn = site
    conn.execute(
        "INSERT INTO billing_settings (key, value) VALUES ('trial_days', '14') "
        "ON CONFLICT (key) DO UPDATE SET value = excluded.value"
    )
    assert "Free for 14 days" in client.get("/").text


def test_pricing_shows_prices_set_in_the_dashboard(site):
    client, conn = site
    page = client.get("/pricing").text
    assert "Price coming soon" in page
    conn.execute("UPDATE plans SET price_cents = 150000 WHERE code = 'monthly'")
    conn.execute("UPDATE plans SET active = 0 WHERE code = 'yearly'")
    page = client.get("/pricing").text
    assert "KES 1,500.00" in page
    assert "Yearly" not in page
    # M-Pesa billing isn't set up in this Hub, so there is no pay link.
    assert 'href="/pay"' not in page


def test_download_links_come_from_settings(tmp_path):
    client, _ = make_client(
        tmp_path,
        site_play_url="https://play.google.com/store/apps/details?id=ke.dukapos.duka_pos",
        site_windows_url="https://downloads.example.test/DukaPOS-setup.exe",
    )
    with client:
        page = client.get("/download").text
    assert "details?id=ke.dukapos.duka_pos" in page
    assert "DukaPOS-setup.exe" in page
    assert "Coming soon" not in page


def test_download_says_coming_soon_without_links(site):
    client, _ = site
    page = client.get("/download").text
    assert "Coming soon to Google Play" in page


def test_pay_link_shows_when_billing_is_ready(tmp_path):
    client, _ = make_client(
        tmp_path,
        billing_mpesa_shortcode="174379",
        billing_mpesa_consumer_key="k",
        billing_mpesa_consumer_secret="s",
        billing_mpesa_passkey="p",
        billing_callback_secret="cb",
        public_url="https://hub.example.test",
    )
    with client:
        assert 'href="/pay"' in client.get("/pricing").text


def test_privacy_has_no_pricing_or_pay_links(site):
    # The Play app links /privacy, so it must not steer to other payment methods.
    client, _ = site
    page = client.get("/privacy").text
    assert "Brevo" in page
    assert 'href="/pay"' not in page
    assert 'href="/pricing"' not in page
