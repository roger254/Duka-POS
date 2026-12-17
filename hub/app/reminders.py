"""Subscription reminder emails to shop owners.

Sent to the shop's owner_email, each kind at most once per paid period:

    week     7 days or less before the trial or subscription ends
    day      1 day or less before it ends
    grace    it has ended, and the shop goes read-only when the grace period is over
    expired  the shop is read-only (only in the first 7 days, so old shops aren't mailed)

Only the most urgent kind due right now is sent, so a shop seen late gets one email, not three.
A row in subscription_reminders is claimed before sending, so two Hub processes never send
the same email. If sending fails the claim is removed and the next run tries again.
"""

import asyncio
import logging
import sqlite3
from collections.abc import Callable
from datetime import datetime, timedelta, timezone

from app import billing
from app.db import connect
from app.mailer import Mailer

log = logging.getLogger("duka_hub.reminders")

EAT = timezone(timedelta(hours=3), "EAT")
EXPIRED_MAIL_DAYS = 7
KINDS = ("week", "day", "grace", "expired")


def kind_due(sub: dict, now: datetime) -> str | None:
    """The reminder [sub] (from billing.describe) needs at [now], or None."""
    if sub["status"] == "suspended":
        return None
    paid_until = billing.parse(sub["paid_until"])
    grace_until = billing.parse(sub["grace_until"])
    if now < paid_until:
        left = paid_until - now
        if left <= timedelta(days=1):
            return "day"
        if left <= timedelta(days=7):
            return "week"
        return None
    if now < grace_until:
        return "grace"
    if now < grace_until + timedelta(days=EXPIRED_MAIL_DAYS):
        return "expired"
    return None


def _day(dt: datetime) -> str:
    return dt.astimezone(EAT).strftime("%a %d %b %Y")


def message(kind: str, shop_name: str, sub: dict, pay_url: str) -> tuple[str, str]:
    """(subject, body) for one reminder."""
    what = "free trial" if sub["on_trial"] else "subscription"
    ends = _day(billing.parse(sub["paid_until"]))
    read_only = _day(billing.parse(sub["grace_until"]))
    if kind == "week":
        subject = f"Duka POS: {shop_name}'s {what} ends on {ends}"
        lead = f"The {what} for {shop_name} ends on {ends}."
    elif kind == "day":
        subject = f"Duka POS: {shop_name}'s {what} ends tomorrow"
        lead = f"The {what} for {shop_name} ends on {ends}."
    elif kind == "grace":
        subject = f"Duka POS: {shop_name}'s {what} has ended"
        lead = (
            f"The {what} for {shop_name} ended on {ends}. The shop can keep selling until "
            f"{read_only}, then Duka POS becomes read-only (you can still see your records)."
        )
    else:
        subject = f"Duka POS: {shop_name} is now read-only"
        lead = (
            f"The {what} for {shop_name} ended on {ends}, so Duka POS is now read-only. "
            "Your records are safe and selling comes back as soon as you renew."
        )
    how = (
        f"To renew, sign in at {pay_url} with this email address and pay by M-Pesa."
        if pay_url
        else "To renew, open Duka POS and go to Shop settings > Subscription."
    )
    body = (
        f"Hello,\n\n{lead}\n\n{how}\n\n"
        "If you already paid, you can ignore this email.\n\n"
        "Duka POS\n"
    )
    return subject, body


def send_due(
    conn: sqlite3.Connection,
    mailer: Mailer,
    *,
    pay_url: str = "",
    now: datetime | None = None,
) -> int:
    """Sends every reminder that is due. Returns how many were sent."""
    now = now or billing.now_utc()
    grace_days = billing.setting(conn, "grace_days", 7)
    trial_max = billing.setting(conn, "trial_max_devices", 3)
    rows = conn.execute(
        """SELECT s.*, p.code AS plan_code, p.max_devices AS plan_max_devices,
                  sh.name AS shop_name, sh.owner_email
           FROM subscriptions s
           JOIN shops sh ON sh.id = s.shop_id
           LEFT JOIN plans p ON p.id = s.plan_id
           WHERE sh.active = 1 AND sh.owner_email IS NOT NULL AND sh.owner_email != ''"""
    ).fetchall()
    sent = 0
    for row in rows:
        sub = billing.describe(row, now, grace_days=grace_days, trial_max_devices=trial_max)
        kind = kind_due(sub, now)
        if kind is None:
            continue
        claimed = conn.execute(
            "INSERT OR IGNORE INTO subscription_reminders (shop_id, paid_until, kind, sent_at) "
            "VALUES (?, ?, ?, ?)",
            (row["shop_id"], sub["paid_until"], kind, billing.iso(now)),
        ).rowcount
        if not claimed:
            continue
        subject, body = message(kind, row["shop_name"], sub, pay_url)
        try:
            mailer.send(row["owner_email"], subject, body)
        except Exception:
            log.exception("reminder %s for shop %s not sent, will retry", kind, row["shop_id"])
            conn.execute(
                "DELETE FROM subscription_reminders "
                "WHERE shop_id = ? AND paid_until = ? AND kind = ?",
                (row["shop_id"], sub["paid_until"], kind),
            )
            continue
        log.info("reminder %s sent for shop %s", kind, row["shop_id"])
        sent += 1
    return sent


async def run_forever(
    db_path: str,
    mailer: Mailer,
    *,
    pay_url: str,
    every: timedelta,
    first_delay: timedelta = timedelta(minutes=1),
    sleep: Callable = asyncio.sleep,
) -> None:
    """Checks for due reminders every [every] until cancelled. Errors are logged, not raised."""

    def once() -> int:
        conn = connect(db_path)
        try:
            return send_due(conn, mailer, pay_url=pay_url)
        finally:
            conn.close()

    await sleep(first_delay.total_seconds())
    while True:
        try:
            await asyncio.to_thread(once)
        except Exception:
            log.exception("reminder run failed")
        await sleep(every.total_seconds())
