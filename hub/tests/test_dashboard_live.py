import logging
from datetime import timedelta

from fastapi.testclient import TestClient

from app import billing, logbuffer, signup
from app.config import Settings
from app.keys import new_encryption_key
from app.main import create_app
from tests.test_admin_web import hub, log_in  # noqa: F401 - pytest fixture

POLL = {"HX-Request": "true", "HX-Trigger": "log-lines"}


def _access(status: int) -> logging.LogRecord:
    return logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        __file__,
        1,
        '%s - "%s %s HTTP/%s" %d',
        ("1.2.3.4:5", "POST", "/v1/signup/start", "1.1", status),
        None,
    )


def test_failed_requests_are_kept_and_successful_ones_skipped():
    ring = logbuffer.RingHandler()
    ring.emit(_access(200))
    ring.emit(_access(304))
    ring.emit(_access(403))
    lines = ring.recent()
    assert len(lines) == 1 and "403" in lines[0]["message"]


def test_lists_refresh_themselves(hub):  # noqa: F811
    log_in(hub)
    logs = hub["client"].get("/admin/logs").text
    assert 'hx-trigger="every 10s"' in logs
    shops = hub["client"].get("/admin/shops").text
    assert 'hx-trigger="every 30s"' in shops


def test_automatic_refresh_does_not_keep_the_session_alive(hub):  # noqa: F811
    log_in(hub)
    conn = hub["conn"]
    old = billing.iso(billing.now_utc() - timedelta(minutes=10))
    conn.execute("UPDATE admin_sessions SET last_seen_at = ?", (old,))

    r = hub["client"].get("/admin/logs", headers=POLL)
    assert r.status_code == 200
    assert conn.execute("SELECT last_seen_at FROM admin_sessions").fetchone()[0] == old

    # A click (no auto-refresh trigger) still counts as activity.
    hub["client"].get("/admin/logs", headers={"HX-Request": "true"})
    assert conn.execute("SELECT last_seen_at FROM admin_sessions").fetchone()[0] != old


def test_refused_sign_up_says_why_in_the_logs(tmp_path):
    settings = Settings(
        app_version="t", db_path=str(tmp_path / "h.sqlite3"), encryption_key=new_encryption_key()
    )
    with TestClient(create_app(settings)) as client:
        body = {"email": "amina@example.com", "shop_name": "S"}
        assert client.post("/v1/signup/start", json=body).status_code == 403
    assert logbuffer.BUFFER.recent(text="HUB_EMAIL_SIGNUP is off", limit=1)


def test_emails_are_masked_in_logs():
    assert signup.mask_email("amina@example.com") == "a***@example.com"
    assert signup.mask_email("broken") == "***"
