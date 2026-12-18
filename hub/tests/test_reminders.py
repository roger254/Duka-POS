import asyncio
from datetime import UTC, datetime, timedelta

import pytest

from app import billing, reminders
from app.db import LATEST_VERSION, connect, migrate
from app.keys import Vault, new_encryption_key
from app.payments import create_shop
from tests.test_email_signup import Outbox

START = datetime(2026, 12, 1, 9, 0, tzinfo=UTC)
PAY = "https://hub.example.test/pay"


@pytest.fixture
def db():
    conn = connect(":memory:")
    migrate(conn)
    vault = Vault(new_encryption_key())
    shop_id, _ = create_shop(conn, vault, "Mama Njeri Hardware")
    conn.execute("UPDATE shops SET owner_email = 'amina@example.com' WHERE id = ?", (shop_id,))
    billing.set_setting(conn, "trial_days", 30)
    billing.start_trial(conn, shop_id, START)  # trial ends 31 Dec 09:00 UTC
    return conn, shop_id, vault


def at(days: float) -> datetime:
    """[days] after the trial ends (negative = before)."""
    return START + timedelta(days=30 + days)


def test_nothing_is_sent_long_before_the_end(db):
    conn, _, _ = db
    outbox = Outbox()
    assert reminders.send_due(conn, outbox, pay_url=PAY, now=at(-10)) == 0
    assert outbox.sent == []


def test_each_kind_is_sent_once_at_the_right_time(db):
    conn, _, _ = db
    outbox = Outbox()
    for days, kind_words in (
        (-6, "ends on Thu 31 Dec 2026"),
        (-0.5, "ends tomorrow"),
        (1, "has ended"),
        (8, "is now read-only"),
    ):
        assert reminders.send_due(conn, outbox, pay_url=PAY, now=at(days)) == 1
        # A second run in the same window sends nothing.
        assert reminders.send_due(conn, outbox, pay_url=PAY, now=at(days) + timedelta(hours=1)) == 0
        to, subject, body = outbox.sent[-1]
        assert to == "amina@example.com"
        assert kind_words in subject
        assert "Mama Njeri Hardware" in subject
        assert "free trial" in body
        assert PAY in body
    assert len(outbox.sent) == 4
    # Long expired shops are not mailed again.
    assert reminders.send_due(conn, outbox, pay_url=PAY, now=at(30)) == 0


def test_a_shop_seen_late_gets_only_the_most_urgent_email(db):
    conn, _, _ = db
    outbox = Outbox()
    assert reminders.send_due(conn, outbox, now=at(-0.2)) == 1
    assert "tomorrow" in outbox.sent[0][1]
    # Without the billing website the email says where to renew in the app.
    assert "Shop settings > Subscription" in outbox.sent[0][2]


def test_paying_starts_a_new_period_with_fresh_reminders(db):
    conn, shop_id, _ = db
    outbox = Outbox()
    reminders.send_due(conn, outbox, now=at(-6))
    billing.extend(conn, shop_id, plan_code="monthly", source="admin", reference="t1", now=at(-5))
    sub = billing.status(conn, shop_id, at(-5))
    assert reminders.send_due(conn, outbox, now=at(-5)) == 0
    # A week before the new end the owner hears again, as a paying shop.
    new_end = billing.parse(sub["paid_until"])
    assert reminders.send_due(conn, outbox, now=new_end - timedelta(days=3)) == 1
    assert "subscription" in outbox.sent[-1][1]


def test_suspended_closed_and_emailless_shops_get_nothing(db):
    conn, shop_id, vault = db
    outbox = Outbox()
    billing.set_suspended(conn, shop_id, True)
    other, _ = create_shop(conn, vault, "No email shop")
    billing.start_trial(conn, other, START)
    closed, _ = create_shop(conn, vault, "Closed shop")
    conn.execute(
        "UPDATE shops SET owner_email = 'x@example.com', active = 0 WHERE id = ?", (closed,)
    )
    billing.start_trial(conn, closed, START)
    assert reminders.send_due(conn, outbox, now=at(-3)) == 0


def test_a_failed_send_is_retried_next_run(db):
    conn, _, _ = db
    assert reminders.send_due(conn, Outbox(fail=True), now=at(-3)) == 0
    outbox = Outbox()
    assert reminders.send_due(conn, outbox, now=at(-3)) == 1


def test_run_forever_checks_on_a_timer_and_stops_when_cancelled(tmp_path, db):
    path = str(tmp_path / "hub.sqlite3")
    conn = connect(path)
    migrate(conn)
    shop_id, _ = create_shop(conn, Vault(new_encryption_key()), "Timer shop")
    conn.execute("UPDATE shops SET owner_email = 't@example.com' WHERE id = ?", (shop_id,))
    # Trial ends in 2 days from the real clock, so a 'week' reminder is due now.
    billing.start_trial(conn, shop_id, billing.now_utc() - timedelta(days=28))
    outbox = Outbox()
    sleeps = []

    async def fake_sleep(seconds):
        sleeps.append(seconds)
        if len(sleeps) > 2:
            raise asyncio.CancelledError

    with pytest.raises(asyncio.CancelledError):
        asyncio.run(
            reminders.run_forever(
                path, outbox, pay_url="", every=timedelta(minutes=60), sleep=fake_sleep
            )
        )
    assert sleeps == [60, 3600, 3600]
    assert len(outbox.sent) == 1


def test_migration_v13_adds_the_reminders_table(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    migrate(conn)
    assert conn.execute("PRAGMA user_version").fetchone()[0] == LATEST_VERSION
    # Back to v12: drop what v13 and later made.
    conn.execute("DROP TABLE subscription_reminders")
    conn.execute("DROP TABLE sync_rejections")
    conn.execute("DROP TABLE offline_sales")
    conn.execute("DROP TABLE app_policy")
    conn.execute("ALTER TABLE devices DROP COLUMN app_version")
    conn.execute("PRAGMA user_version = 12")
    assert migrate(conn) == LATEST_VERSION
    assert conn.execute("SELECT count(*) FROM subscription_reminders").fetchone()[0] == 0
