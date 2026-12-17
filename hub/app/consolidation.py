"""Consolidating offline sales (docs/Hub_Required_Plan.md, phase C).

A till keeps selling without the internet. When it is back online its sales sync, and any that
reached the Hub more than sync.OFFLINE_AFTER after they were made are listed in offline_sales.
They count in reports straight away. The owner checks them and accepts them, one or all.
"""

import json
import sqlite3

from app import billing

MAX_LIST = 500


def pending(conn: sqlite3.Connection, shop_id: int) -> list[dict]:
    """Offline sales not accepted yet, oldest first, with the details the owner checks."""
    rows = conn.execute(
        """SELECT o.sale_uuid, o.made_at, o.synced_at, d.name AS device_name,
                  s.payload AS sale
           FROM offline_sales o
           LEFT JOIN devices d ON d.id = o.device_id
           LEFT JOIN sync_records s
             ON s.shop_id = o.shop_id AND s.entity = 'sales' AND s.uuid = o.sale_uuid
           WHERE o.shop_id = ? AND o.accepted_at IS NULL
           ORDER BY o.made_at, o.sale_uuid
           LIMIT ?""",
        (shop_id, MAX_LIST),
    ).fetchall()
    cashiers = _user_names(conn, shop_id)
    out = []
    for r in rows:
        sale = json.loads(r["sale"]) if r["sale"] else {}
        out.append(
            {
                "sale_uuid": r["sale_uuid"],
                "receipt_number": sale.get("receipt_number"),
                "status": sale.get("status"),
                "total_cents": sale.get("total_cents"),
                "cashier": cashiers.get(sale.get("user_uuid")),
                "device": r["device_name"],
                "made_at": r["made_at"],
                "synced_at": r["synced_at"],
            }
        )
    return out


def count_pending(conn: sqlite3.Connection, shop_id: int) -> int:
    return conn.execute(
        "SELECT COUNT(*) FROM offline_sales WHERE shop_id = ? AND accepted_at IS NULL", (shop_id,)
    ).fetchone()[0]


def accept(conn: sqlite3.Connection, shop_id: int, sale_uuids: list[str] | None) -> int:
    """Marks sales as checked: the listed ones, or all pending when [sale_uuids] is None."""
    now = billing.iso(billing.now_utc())
    if sale_uuids is None:
        cur = conn.execute(
            "UPDATE offline_sales SET accepted_at = ? WHERE shop_id = ? AND accepted_at IS NULL",
            (now, shop_id),
        )
        return cur.rowcount
    done = 0
    for uuid in sale_uuids:
        done += conn.execute(
            "UPDATE offline_sales SET accepted_at = ? "
            "WHERE shop_id = ? AND sale_uuid = ? AND accepted_at IS NULL",
            (now, shop_id, uuid),
        ).rowcount
    return done


def _user_names(conn: sqlite3.Connection, shop_id: int) -> dict[str, str]:
    rows = conn.execute(
        "SELECT uuid, json_extract(payload, '$.name') AS name FROM sync_records "
        "WHERE shop_id = ? AND entity = 'users'",
        (shop_id,),
    ).fetchall()
    return {r["uuid"]: r["name"] for r in rows}
