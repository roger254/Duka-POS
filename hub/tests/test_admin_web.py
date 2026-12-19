import time
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app import admin, admin_auth, billing
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key
from app.main import create_app
from app.payments import create_shop

EMAIL = "boss@example.com"
PASSWORD = "correct horse battery"


def code_now(secret: str, offset_steps: int = 0) -> str:
    return admin_auth.totp_at(secret, int(time.time() // 30) + offset_steps)


@pytest.fixture
def hub(tmp_path):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(Settings(app_version="t", db_path=db_path, encryption_key=key))
    with TestClient(app, follow_redirects=False) as client:
        conn = connect(db_path)
        vault = Vault(key)
        secret = admin_auth.create_admin(conn, vault, EMAIL, PASSWORD)
        shop_id, _ = create_shop(conn, vault, "Mama Njeri Hardware")
        billing.status(conn, shop_id)  # start its trial
        yield {"client": client, "conn": conn, "secret": secret, "shop_id": shop_id}
        conn.close()


def log_in(hub, code: str | None = None):
    return hub["client"].post(
        "/admin/login",
        data={"email": EMAIL, "password": PASSWORD, "code": code or code_now(hub["secret"])},
    )


def csrf_of(hub) -> str:
    return hub["conn"].execute("SELECT csrf FROM admin_sessions").fetchone()[0]


# ------------------------------------------------------------------ TOTP


def test_totp_matches_the_rfc_6238_test_vector():
    # RFC 6238 appendix B: secret "12345678901234567890", T = 59 s -> 94287082 (8 digits).
    secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    assert admin_auth.totp_at(secret, 59 // 30) == "287082"
    assert admin_auth.matching_step(secret, "287082", now=59) == 1
    assert admin_auth.matching_step(secret, "287 082", now=59 + 30) == 1  # one step late is ok
    assert admin_auth.matching_step(secret, "287082", now=59 + 90) is None
    assert admin_auth.matching_step(secret, "abcdef", now=59) is None


def test_totp_uri_names_the_issuer_and_account():
    uri = admin_auth.totp_uri("ABC", EMAIL)
    assert uri.startswith("otpauth://totp/Duka%20POS%20Admin%3Aboss%40example.com?secret=ABC")


# ------------------------------------------------------------------ login


def test_pages_need_a_login(hub):
    for path in ("/admin", "/admin/shops", f"/admin/shops/{hub['shop_id']}"):
        r = hub["client"].get(path)
        assert r.status_code == 303 and r.headers["location"] == "/admin/login"
    r = hub["client"].get("/admin/shops", headers={"HX-Request": "true"})
    assert r.headers["hx-redirect"] == "/admin/login"


def test_login_with_password_and_code_opens_the_overview(hub):
    r = log_in(hub)
    assert r.status_code == 303 and r.headers["location"] == "/admin"
    cookie = r.headers["set-cookie"].lower()
    assert "httponly" in cookie and "samesite=strict" in cookie and "path=/admin" in cookie
    page = hub["client"].get("/admin")
    assert page.status_code == 200
    assert "Overview" in page.text and "Mama Njeri Hardware" in page.text
    assert hub["conn"].execute("SELECT action FROM admin_audit").fetchone()[0] == "login"


@pytest.mark.parametrize(
    "data",
    [
        {"email": EMAIL, "password": "wrong password!", "code": None},
        {"email": EMAIL, "password": PASSWORD, "code": "000000"},
        {"email": "nobody@example.com", "password": PASSWORD, "code": None},
    ],
)
def test_any_wrong_part_gives_the_same_message(hub, data):
    data = data | {"code": data["code"] or code_now(hub["secret"])}
    r = hub["client"].post("/admin/login", data=data)
    assert r.status_code == 401
    assert "Email, password or code is wrong." in r.text
    assert "set-cookie" not in r.headers


def test_a_code_cannot_be_used_twice(hub):
    code = code_now(hub["secret"])
    assert log_in(hub, code).status_code == 303
    hub["client"].cookies.clear()
    assert log_in(hub, code).status_code == 401


def test_five_wrong_logins_lock_the_email_for_a_while(hub):
    for _ in range(admin_auth.MAX_FAILS_PER_EMAIL):
        hub["client"].post("/admin/login", data={"email": EMAIL, "password": "x" * 12, "code": "1"})
    r = log_in(hub)
    assert r.status_code == 429 and "Too many attempts" in r.text


def test_idle_session_ends(hub):
    log_in(hub)
    old = billing.iso(billing.now_utc() - admin_auth.IDLE_TIMEOUT - timedelta(seconds=1))
    hub["conn"].execute("UPDATE admin_sessions SET last_seen_at = ?", (old,))
    assert hub["client"].get("/admin").status_code == 303
    assert hub["conn"].execute("SELECT COUNT(*) FROM admin_sessions").fetchone()[0] == 0


def test_logout_needs_csrf_and_ends_the_session(hub):
    log_in(hub)
    assert hub["client"].post("/admin/logout", data={"csrf": "nope"}).status_code == 403
    r = hub["client"].post("/admin/logout", data={"csrf": csrf_of(hub)})
    assert r.status_code == 303
    assert hub["conn"].execute("SELECT COUNT(*) FROM admin_sessions").fetchone()[0] == 0


def test_security_headers_on_admin_pages(hub):
    r = hub["client"].get("/admin/login")
    assert "script-src 'self'" in r.headers["content-security-policy"]
    assert "frame-ancestors 'none'" in r.headers["content-security-policy"]
    assert r.headers["x-frame-options"] == "DENY"
    assert r.headers["cache-control"] == "no-store"
    assert "content-security-policy" not in hub["client"].get("/healthz").headers


def test_static_assets_are_served(hub):
    assert hub["client"].get("/admin/static/admin.css").status_code == 200
    assert hub["client"].get("/admin/static/htmx.min.js").status_code == 200


# ------------------------------------------------------------------ shops


def test_shop_list_search_and_status_filter(hub):
    vault_shop = create_shop(hub["conn"], Vault(new_encryption_key()), "Kibanda Kidogo")[0]
    log_in(hub)
    page = hub["client"].get("/admin/shops")
    assert "Mama Njeri Hardware" in page.text and "Kibanda Kidogo" in page.text
    rows = hub["client"].get("/admin/shops?q=kibanda", headers={"HX-Request": "true"})
    assert "Kibanda Kidogo" in rows.text and "Mama Njeri" not in rows.text
    assert "<html" not in rows.text  # HTMX gets only the rows
    # Listing never starts a trial: the new shop is "not started".
    not_started = hub["client"].get("/admin/shops?status=not+started").text
    assert "Kibanda Kidogo" in not_started and "Mama Njeri" not in not_started
    assert (
        hub["conn"]
        .execute("SELECT COUNT(*) FROM subscriptions WHERE shop_id = ?", (vault_shop,))
        .fetchone()[0]
        == 0
    )


def test_names_are_escaped(hub):
    hub["conn"].execute("UPDATE shops SET name = '<script>alert(1)</script>'")
    log_in(hub)
    text = hub["client"].get("/admin/shops").text
    assert "<script>alert(1)</script>" not in text
    assert "&lt;script&gt;" in text


def test_extend_from_the_shop_page_is_audited(hub):
    log_in(hub)
    shop = hub["shop_id"]
    before = billing.status(hub["conn"], shop)["paid_until"]
    r = hub["client"].post(
        f"/admin/shops/{shop}/extend",
        data={"days": "10", "note": "launch offer"},
        headers={"HX-Request": "true", "X-CSRF-Token": csrf_of(hub)},
    )
    assert r.status_code == 200 and 'id="subscription-card"' in r.text
    after = billing.status(hub["conn"], shop)["paid_until"]
    assert billing.parse(after) - billing.parse(before) == timedelta(days=10)
    action, detail = (
        hub["conn"]
        .execute("SELECT action, detail FROM admin_audit WHERE shop_id = ?", (shop,))
        .fetchone()
    )
    assert action == "extend" and "launch offer" in detail
    assert "launch offer" in hub["client"].get(f"/admin/shops/{shop}").text


def test_set_plan_and_date_from_the_shop_page(hub):
    log_in(hub)
    shop = hub["shop_id"]
    page = hub["client"].get(f"/admin/shops/{shop}").text
    assert 'id="set-subscription"' in page and 'value="yearly"' in page
    r = hub["client"].post(
        f"/admin/shops/{shop}/subscription",
        data={"plan": "yearly", "paid_until": "2027-06-30", "note": "pilot shop"},
        headers={"HX-Request": "true", "X-CSRF-Token": csrf_of(hub)},
    )
    assert r.status_code == 200 and 'value="2027-06-30"' in r.text
    st = billing.status(hub["conn"], shop)
    # The last paid day runs to 23:59:59 Nairobi time (20:59:59 UTC).
    assert st["plan"] == "yearly" and st["paid_until"] == "2027-06-30T20:59:59Z"
    action = hub["conn"].execute("SELECT action FROM admin_audit WHERE shop_id = ?", (shop,))
    assert action.fetchone()[0] == "set_subscription"
    # Back to trial.
    r = hub["client"].post(
        f"/admin/shops/{shop}/subscription",
        data={"plan": "trial", "paid_until": "2027-01-15"},
        headers={"HX-Request": "true", "X-CSRF-Token": csrf_of(hub)},
    )
    assert billing.status(hub["conn"], shop)["on_trial"] is True


def test_actions_without_csrf_change_nothing(hub):
    log_in(hub)
    shop = hub["shop_id"]
    before = billing.status(hub["conn"], shop)
    for path, data in (
        (f"/admin/shops/{shop}/extend", {"days": "10"}),
        (f"/admin/shops/{shop}/subscription", {"plan": "yearly", "paid_until": "2027-06-30"}),
        (f"/admin/shops/{shop}/suspend", {}),
    ):
        assert hub["client"].post(path, data=data).status_code == 403
    assert billing.status(hub["conn"], shop) == before


def test_suspend_and_resume(hub):
    log_in(hub)
    shop = hub["shop_id"]
    headers = {"HX-Request": "true", "X-CSRF-Token": csrf_of(hub)}
    r = hub["client"].post(f"/admin/shops/{shop}/suspend", headers=headers)
    assert ">suspended<" in r.text and billing.status(hub["conn"], shop)["read_only"]
    r = hub["client"].post(f"/admin/shops/{shop}/resume", headers=headers)
    assert ">trial<" in r.text
    assert hub["client"].post("/admin/shops/999/suspend", headers=headers).status_code == 404
    assert hub["client"].post(f"/admin/shops/{shop}/explode", headers=headers).status_code == 404


# ------------------------------------------------------------------ upgrade + CLI


def test_v7_database_upgrades_to_v8(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in range(1, 8):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 8
    assert conn.execute("SELECT COUNT(*) FROM admins").fetchone()[0] == 0
    assert conn.execute("SELECT COUNT(*) FROM shops").fetchone()[0] == 1
    conn.close()


def test_create_admin_command(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("HUB_DB_PATH", str(tmp_path / "hub.sqlite3"))
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", new_encryption_key())
    answers = iter([PASSWORD, PASSWORD])
    monkeypatch.setattr(admin.getpass, "getpass", lambda _: next(answers))
    assert admin.main(["create-admin", EMAIL]) == 0
    out = capsys.readouterr().out
    assert "otpauth://totp/" in out and PASSWORD not in out

    answers = iter(["short", "short"])
    assert admin.main(["create-admin", "two@example.com"]) == 2
    answers = iter([PASSWORD, "different password"])
    assert admin.main(["create-admin", "three@example.com"]) == 2


# ------------------------------------------------------------------ payments, logs, settings


def test_payments_page_lists_and_filters(hub):
    billing.extend(
        hub["conn"],
        hub["shop_id"],
        source="mpesa",
        reference="RKH7KICX13",
        amount_cents=150000,
        plan_code="monthly",
    )
    billing.extend(
        hub["conn"], hub["shop_id"], source="admin", reference="a-1", days=5, note="gift"
    )
    log_in(hub)
    page = hub["client"].get("/admin/payments").text
    assert "RKH7KICX13" in page and "a-1" in page
    assert "KES 1,500.00" in page  # paid total excludes the free extension
    mpesa_only = hub["client"].get("/admin/payments?source=mpesa").text
    assert "RKH7KICX13" in mpesa_only and "a-1" not in mpesa_only


def test_logs_page_shows_recent_hub_lines_and_audit(hub):
    import logging

    logging.getLogger("duka_hub.test").warning("disk almost full on purpose")
    log_in(hub)
    page = hub["client"].get("/admin/logs")
    assert "disk almost full on purpose" in page.text
    assert ">login<" in page.text  # the audit log shows this login (CSS capitalises it)
    rows = hub["client"].get("/admin/logs?level=error&q=disk", headers={"HX-Request": "true"})
    assert "disk almost full" not in rows.text and "<html" not in rows.text


def test_settings_change_trial_and_plan_price(hub):
    log_in(hub)
    csrf = csrf_of(hub)
    r = hub["client"].post(
        "/admin/settings/billing",
        data={
            "trial_days": "14",
            "grace_days": "3",
            "trial_max_devices": "2",
            "trial_max_products": "50",
            "csrf": csrf,
        },
    )
    assert r.status_code == 200 and "saved" in r.text
    assert billing.setting(hub["conn"], "trial_days", 0) == 14
    assert billing.setting(hub["conn"], "trial_max_products", 0) == 50
    plan_id = hub["conn"].execute("SELECT id FROM plans WHERE code = 'monthly'").fetchone()[0]
    data = {"name": "Monthly", "price": "1,500", "max_devices": "4", "active": "1", "csrf": csrf}
    r = hub["client"].post(f"/admin/settings/plans/{plan_id}", data=data)
    assert r.status_code == 200
    row = (
        hub["conn"]
        .execute("SELECT price_cents, max_devices, active FROM plans WHERE id = ?", (plan_id,))
        .fetchone()
    )
    assert tuple(row) == (150000, 4, 1)
    bad = hub["client"].post(f"/admin/settings/plans/{plan_id}", data=data | {"price": "-5"})
    assert bad.status_code == 400
    assert (
        hub["client"]
        .post(f"/admin/settings/plans/{plan_id}", data=data | {"csrf": "x"})
        .status_code
        == 403
    )
    actions = [r[0] for r in hub["conn"].execute("SELECT action FROM admin_audit ORDER BY id")]
    assert "billing_settings" in actions and "plan" in actions


def test_settings_lists_the_app_versions_devices_have_reported(hub):
    log_in(hub)
    page = hub["client"].get("/admin/settings")
    assert "No device has reported a version yet" in page.text  # nothing reported yet

    # A device that has reported its version.
    conn = hub["conn"]
    conn.execute(
        "INSERT INTO devices (shop_id, name, device_type, receipt_prefix, token_hash, app_version) "
        "VALUES (?, 'Main till', 'till', 'TILL1', 'h1', '0.2.3')",
        (hub["shop_id"],),
    )
    conn.commit()
    page = hub["client"].get("/admin/settings")
    assert "0.2.3" in page.text and "Versions devices have reported" in page.text
    # And it is a picker (a select), not just a suggestion list.
    assert 'id="min-version-pick"' in page.text


def test_app_versions_are_sorted_newest_first_numerically(tmp_path):
    # 0.2.10 is newer than 0.2.3, which plain string sorting gets wrong.
    from app.apppolicy import parse_version

    versions = ["0.2.3", "0.2.10", "0.1.0", "0.2.3-test.4"]
    ordered = sorted(versions, key=lambda v: (parse_version(v) or (0,), v), reverse=True)
    assert ordered[0] == "0.2.10"
    assert ordered[1].startswith("0.2.3")


def test_refresh_button_without_credentials_says_so(hub):
    log_in(hub)
    r = hub["client"].post("/admin/settings/play-refresh", data={"csrf": csrf_of(hub)})
    assert r.status_code == 200
    assert "HUB_PLAY_SERVICE_ACCOUNT_FILE" in r.text
    assert "Play not connected" in r.text


def test_refresh_button_without_csrf_is_refused(hub):
    log_in(hub)
    r = hub["client"].post("/admin/settings/play-refresh", data={"csrf": "x"})
    assert r.status_code == 403


def test_app_policy_can_store_the_play_latest_version(hub):
    from app.apppolicy import AppPolicy

    policy = AppPolicy(hub["conn"])
    assert policy.get()["play_latest"] == ""
    policy.set_play_latest("10")
    assert policy.get()["play_latest"] == "10"
    assert policy.get()["play_checked_at"] is not None
    # Showing a Play latest version must not turn enforcement on by itself.
    assert policy.get()["mode"] == "off"


def test_migration_v17_adds_the_play_latest_columns(tmp_path):
    from app.db import LATEST_VERSION, connect, migrate

    conn = connect(str(tmp_path / "old.sqlite3"))
    migrate(conn)
    assert conn.execute("PRAGMA user_version").fetchone()[0] == LATEST_VERSION
    # Back to v16: drop what v17 added.
    conn.execute("ALTER TABLE app_policy DROP COLUMN play_latest")
    conn.execute("ALTER TABLE app_policy DROP COLUMN play_checked_at")
    conn.execute("PRAGMA user_version = 16")
    assert migrate(conn) == LATEST_VERSION
    conn.execute("INSERT INTO app_policy (id, mode) VALUES (1, 'off')")
    row = conn.execute(
        "SELECT play_latest, play_checked_at FROM app_policy WHERE id = 1"
    ).fetchone()
    assert row["play_latest"] == "" and row["play_checked_at"] is None
