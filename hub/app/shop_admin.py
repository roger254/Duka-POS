"""Closing, reopening and deleting shops (admin dashboard).

- Close: the shop's API key stops working and every device is revoked (they must be linked
  again after a reopen). Nothing is deleted, so it is safe for any shop.
- Delete: removes the shop and everything synced from it. Only allowed when the shop has no
  money records (M-Pesa requests, received or unmatched payments, subscription payments):
  those are an append-only ledger and are never deleted. Meant for test and duplicate shops.
"""

import logging
import sqlite3

from app import billing

log = logging.getLogger("duka_hub.shops")

# Tables that hold money. A shop with rows in any of them can be closed, never deleted.
MONEY_TABLES = ("stk_requests", "received_payments", "unmatched_payments", "subscription_payments")


class ShopAdminError(Exception):
    pass


def money_records(conn: sqlite3.Connection, shop_id: int) -> int:
    # Table names come from the fixed tuple above, never from a request.
    sql = "SELECT COUNT(*) FROM {} WHERE shop_id = ?"
    return sum(conn.execute(sql.format(table), (shop_id,)).fetchone()[0] for table in MONEY_TABLES)


def close_shop(conn: sqlite3.Connection, shop_id: int) -> int:
    """Returns how many devices were revoked."""
    now = billing.iso(billing.now_utc())
    conn.execute("BEGIN")
    try:
        conn.execute("UPDATE shops SET active = 0 WHERE id = ?", (shop_id,))
        revoked = conn.execute(
            "UPDATE devices SET revoked_at = ? WHERE shop_id = ? AND revoked_at IS NULL",
            (now, shop_id),
        ).rowcount
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    log.info("Shop #%s closed (%s devices revoked)", shop_id, revoked)
    return revoked


def reopen_shop(conn: sqlite3.Connection, shop_id: int) -> None:
    conn.execute("UPDATE shops SET active = 1 WHERE id = ?", (shop_id,))
    log.info("Shop #%s reopened", shop_id)


def delete_shop(conn: sqlite3.Connection, shop_id: int, typed_name: str) -> str:
    """Deletes the shop when [typed_name] matches its name exactly. Returns the name."""
    row = conn.execute("SELECT name FROM shops WHERE id = ?", (shop_id,)).fetchone()
    if row is None:
        raise ShopAdminError("Shop not found.")
    name = row["name"]
    if typed_name.strip() != name:
        raise ShopAdminError("Type the shop's name exactly to delete it.")
    if money_records(conn, shop_id):
        raise ShopAdminError("This shop has payment records, so it can only be closed.")
    conn.execute("BEGIN")
    try:
        # Children that point at devices first, then the devices, then the shop
        # (the rest go with ON DELETE CASCADE).
        for table in ("shift_requests", "sync_records", "invites", "push_tokens"):
            conn.execute(f"DELETE FROM {table} WHERE shop_id = ?", (shop_id,))  # noqa: S608 - fixed names
        conn.execute("DELETE FROM devices WHERE shop_id = ?", (shop_id,))
        conn.execute("DELETE FROM shops WHERE id = ?", (shop_id,))
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    log.warning("Shop #%s %r deleted", shop_id, name)
    return name
