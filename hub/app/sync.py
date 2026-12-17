"""Hub sync v1 (multi-device Phase 3): push rows from a device, pull everyone's changes.

Rows are stored as JSON per (shop, entity, uuid). Merge rules (docs/Multi_Device_Plan.md):
  * append-only entities: the first push of a uuid wins, repeats are ignored;
  * sales: status only moves forward (awaiting_payment -> paid -> cancelled);
  * master data: last write wins, in order of arrival at the Hub (not device clocks).
Every accepted insert or change gets the shop's next `seq`; pulls return rows after a seq.

Subscription limits (docs/Hub_Required_Plan.md) are enforced here, where a patched app cannot
skip them. Refused records are listed in the reply and kept in sync_rejections:
  * product_limit: a new active product past the trial's product limit;
  * read_only: a new sale made after the shop went read-only;
  * sale_refused: a line, payment or stock movement of a refused sale.
"""

import json
import re
import sqlite3
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

APPEND_ONLY = frozenset({"stock_ledger", "sale_lines", "payments", "shift_logs"})
SALES = "sales"
LAST_WRITE_WINS = frozenset(
    {"products", "product_barcodes", "tax_classes", "users", "shop_settings"}
)
ENTITIES = APPEND_ONLY | LAST_WRITE_WINS | {SALES}

SALE_STATUS_RANK = {"awaiting_payment": 0, "paid": 1, "cancelled": 2}
# A sale reaching the Hub this long after it was made was made offline: the owner checks it.
OFFLINE_AFTER = timedelta(minutes=10)
# Records that belong to a sale (payload field sale_uuid).
SALE_CHILDREN = frozenset({"sale_lines", "payments", "stock_ledger"})

MAX_BATCH = 500
MAX_PULL = 500
MAX_PAYLOAD_BYTES = 64 * 1024
# The shop's single settings row has no uuid of its own.
SHOP_SETTINGS_UUID = "shop"

_UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


class SyncError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _check(record: object, index: int) -> tuple[str, str, dict, str]:
    """Validates one pushed record; returns (entity, uuid, payload, payload as JSON)."""
    where = f"record {index}"
    if not isinstance(record, dict):
        raise SyncError(400, f"{where}: must be an object")
    entity, uuid, payload = record.get("entity"), record.get("uuid"), record.get("payload")
    if entity not in ENTITIES:
        raise SyncError(400, f"{where}: unknown entity {entity!r}")
    ok_uuid = isinstance(uuid, str) and (
        _UUID.match(uuid) or (entity == "shop_settings" and uuid == SHOP_SETTINGS_UUID)
    )
    if not ok_uuid:
        raise SyncError(400, f"{where}: bad uuid")
    if not isinstance(payload, dict):
        raise SyncError(400, f"{where}: payload must be an object")
    if entity == SALES and payload.get("status") not in SALE_STATUS_RANK:
        raise SyncError(400, f"{where}: sale status must be one of {sorted(SALE_STATUS_RANK)}")
    text = json.dumps(payload, separators=(",", ":"), sort_keys=True)
    if len(text.encode()) > MAX_PAYLOAD_BYTES:
        raise SyncError(413, f"{where}: payload too large")
    return entity, uuid, payload, text


@dataclass(frozen=True)
class Limits:
    """What the shop's subscription allows (from billing.status). None = no limit."""

    max_products: int | None = None
    # New sales made after this moment are refused (the shop is read-only from then).
    sales_until: datetime | None = None


def _when(value: object) -> datetime | None:
    """An ISO time from a device ('2026-12-17T10:00:00.123Z'), or None if unreadable."""
    if not isinstance(value, str):
        return None
    try:
        dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=UTC)


def _iso(dt: datetime) -> str:
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _active(payload: dict | None) -> bool:
    return bool(payload and payload.get("active", True))


class Sync:
    def __init__(self, conn: sqlite3.Connection):
        self._conn = conn

    def push(
        self, shop_id: int, device_id: int, records: list, limits: Limits | None = None
    ) -> dict:
        if not isinstance(records, list) or len(records) > MAX_BATCH:
            raise SyncError(400, f"records must be a list of at most {MAX_BATCH}")
        checked = [_check(r, i) for i, r in enumerate(records)]  # all or nothing
        limits = limits or Limits()

        accepted = ignored = 0
        rejected: list[dict] = []
        self._conn.execute("BEGIN IMMEDIATE")  # one writer at a time: seq stays gap-free per batch
        try:
            seq = self._conn.execute(
                "SELECT COALESCE(MAX(seq), 0) FROM sync_records WHERE shop_id = ?", (shop_id,)
            ).fetchone()[0]
            active_products = self._active_products(shop_id)
            for entity, uuid, payload, text in checked:
                existing = self._conn.execute(
                    "SELECT id, payload FROM sync_records "
                    "WHERE shop_id = ? AND entity = ? AND uuid = ?",
                    (shop_id, entity, uuid),
                ).fetchone()
                old = json.loads(existing["payload"]) if existing else None
                reason = self._refusal(shop_id, entity, payload, old, limits, active_products)
                if reason:
                    self._conn.execute(
                        "INSERT OR REPLACE INTO sync_rejections "
                        "(shop_id, entity, uuid, reason, device_id) VALUES (?, ?, ?, ?, ?)",
                        (shop_id, entity, uuid, reason, device_id),
                    )
                    rejected.append({"entity": entity, "uuid": uuid, "reason": reason})
                    continue
                if entity in ("products", SALES):
                    # Allowed now (e.g. after paying): forget an earlier refusal.
                    self._conn.execute(
                        "DELETE FROM sync_rejections WHERE shop_id = ? AND entity = ? AND uuid = ?",
                        (shop_id, entity, uuid),
                    )
                if entity == "products":
                    active_products += int(_active(payload)) - int(_active(old) if old else 0)
                if existing is None:
                    seq += 1
                    self._conn.execute(
                        """
                        INSERT INTO sync_records (shop_id, entity, uuid, payload, seq, device_id)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (shop_id, entity, uuid, text, seq, device_id),
                    )
                    accepted += 1
                    if entity == SALES:
                        self._note_if_offline(shop_id, device_id, uuid, payload)
                elif self._replaces(
                    entity, json.loads(existing["payload"]), payload, existing["payload"], text
                ):
                    seq += 1
                    self._conn.execute(
                        """
                        UPDATE sync_records
                        SET payload = ?, seq = ?, device_id = ?,
                            received_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
                        WHERE id = ?
                        """,
                        (text, seq, device_id, existing["id"]),
                    )
                    accepted += 1
                else:
                    ignored += 1
            self._conn.execute("COMMIT")
        except Exception:
            if self._conn.in_transaction:
                self._conn.execute("ROLLBACK")
            raise
        return {"accepted": accepted, "ignored": ignored, "seq": seq, "rejected": rejected}

    def _note_if_offline(self, shop_id: int, device_id: int, uuid: str, payload: dict) -> None:
        """Lists a new sale for the owner to check when it arrives long after it was made."""
        made = _when(payload.get("created_at"))
        now = datetime.now(UTC)
        if made is None or now - made <= OFFLINE_AFTER:
            return
        self._conn.execute(
            "INSERT OR IGNORE INTO offline_sales "
            "(shop_id, sale_uuid, device_id, made_at, synced_at) VALUES (?, ?, ?, ?, ?)",
            (shop_id, uuid, device_id, _iso(made), _iso(now)),
        )

    def _active_products(self, shop_id: int) -> int:
        return self._conn.execute(
            "SELECT COUNT(*) FROM sync_records WHERE shop_id = ? AND entity = 'products' "
            "AND COALESCE(json_extract(payload, '$.active'), 1) != 0",
            (shop_id,),
        ).fetchone()[0]

    def _refusal(
        self,
        shop_id: int,
        entity: str,
        payload: dict,
        old: dict | None,
        limits: Limits,
        active_products: int,
    ) -> str | None:
        """Why the subscription doesn't allow this record, or None."""
        if entity == "products" and limits.max_products is not None:
            newly_active = _active(payload) and not (old is not None and _active(old))
            if newly_active and active_products >= limits.max_products:
                return "product_limit"
        if entity == SALES and old is None and limits.sales_until is not None:
            # No readable time: treat it as made now.
            made = _when(payload.get("created_at")) or datetime.now(UTC)
            if made > limits.sales_until:
                return "read_only"
        if entity in SALE_CHILDREN and payload.get("sale_uuid"):
            refused = self._conn.execute(
                "SELECT 1 FROM sync_rejections WHERE shop_id = ? AND entity = 'sales' AND uuid = ?",
                (shop_id, payload["sale_uuid"]),
            ).fetchone()
            if refused:
                return "sale_refused"
        return None

    @staticmethod
    def _replaces(entity: str, old: dict, new: dict, old_text: str, new_text: str) -> bool:
        if entity in APPEND_ONLY:
            return False
        if entity == SALES:
            return SALE_STATUS_RANK[new["status"]] > SALE_STATUS_RANK.get(old.get("status"), -1)
        return new_text != old_text  # last write wins; an identical copy changes nothing

    def pull(self, shop_id: int, since: int, limit: int = MAX_PULL) -> dict:
        limit = max(1, min(limit, MAX_PULL))
        rows = self._conn.execute(
            """
            SELECT entity, uuid, payload, seq, device_id FROM sync_records
            WHERE shop_id = ? AND seq > ?
            ORDER BY seq
            LIMIT ?
            """,
            (shop_id, max(0, since), limit + 1),
        ).fetchall()
        more = len(rows) > limit
        rows = rows[:limit]
        return {
            "records": [
                {
                    "entity": r["entity"],
                    "uuid": r["uuid"],
                    "payload": json.loads(r["payload"]),
                    "seq": r["seq"],
                    "device_id": r["device_id"],
                }
                for r in rows
            ],
            "next": rows[-1]["seq"] if rows else max(0, since),
            "more": more,
        }
