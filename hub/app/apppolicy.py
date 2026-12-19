"""App version policy: which app version a device runs, and whether it must update.

The admin sets one policy for the whole Hub (one row in ``app_policy``):

    off     nothing is enforced (but the versions are still tracked)
    prompt  a device older than ``min_version`` shows "update available" with ``notes``
    force   a device older than ``min_version`` cannot be used until it updates

The app sends its version with every device check-in (and on sync), the Hub stores it
on the device row and answers with the policy the app should apply. The app decides
nothing on its own: the Hub is the source of truth, so switching a policy off takes
effect at the next check-in.

Version comparison is numeric on purpose: "0.2.3" < "0.2.10" while "0.2.3" > "0.2.2"
(plain string compare gets the second one wrong). A trailing "+7" build number or a
"-test.4" suffix is ignored: only the dotted numeric part counts.
"""

import sqlite3
from datetime import UTC, datetime

MODES = ("off", "prompt", "force")


class AppPolicyError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def parse_version(value: str | None) -> tuple[int, ...] | None:
    """'0.2.3+7' / 'v0.2.3' / '0.2.3-test.4' -> (0, 2, 3). None when there is no number."""
    if not value:
        return None
    text = value.strip().lstrip("vV")
    if not text:
        return None
    # Stop at the first character that cannot be part of a numeric version.
    head = ""
    for ch in text:
        if ch.isdigit() or ch == ".":
            head += ch
        else:
            break
    parts = [p for p in head.split(".") if p != ""]
    if not parts:
        return None
    try:
        return tuple(int(p) for p in parts)
    except ValueError:
        return None


def is_older(current: str | None, minimum: str | None) -> bool:
    """True when [current] is below [minimum]. Unknown either side = not older."""
    cur, minv = parse_version(current), parse_version(minimum)
    if cur is None or minv is None:
        return False
    # Compare after padding the shorter one: (0, 2) == (0, 2, 0).
    width = max(len(cur), len(minv))
    cur += (0,) * (width - len(cur))
    minv += (0,) * (width - len(minv))
    return cur < minv


def _now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


class AppPolicy:
    def __init__(self, conn: sqlite3.Connection):
        self._conn = conn

    def get(self) -> dict:
        """The current policy. With no row: off, and nothing is enforced."""
        row = self._conn.execute(
            "SELECT mode, min_version, notes, download_url, updated_at, play_latest, "
            "play_checked_at FROM app_policy WHERE id = 1"
        ).fetchone()
        if row is None:
            return {
                "mode": "off",
                "min_version": "",
                "notes": "",
                "download_url": "",
                "updated_at": None,
                "play_latest": "",
                "play_checked_at": None,
            }
        return dict(row)

    def set(
        self,
        *,
        mode: str,
        min_version: str = "",
        notes: str = "",
        download_url: str = "",
    ) -> dict:
        if mode not in MODES:
            raise AppPolicyError(400, f"mode must be one of {', '.join(MODES)}")
        if min_version and parse_version(min_version) is None:
            raise AppPolicyError(400, "min_version must look like 0.2.3")
        if len(notes) > 2000:
            raise AppPolicyError(400, "notes must be at most 2000 characters")
        if download_url and not download_url.startswith(("https://", "http://")):
            raise AppPolicyError(400, "download_url must start with https:// or http://")
        self._conn.execute(
            """
            INSERT INTO app_policy (id, mode, min_version, notes, download_url, updated_at)
            VALUES (1, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                mode = excluded.mode,
                min_version = excluded.min_version,
                notes = excluded.notes,
                download_url = excluded.download_url,
                updated_at = excluded.updated_at
            """,
            (mode, min_version.strip(), notes, download_url.strip(), _now_iso()),
        )
        return self.get()

    def for_version(self, app_version: str | None) -> dict:
        """What a device running [app_version] should be told.

        `update` is 'none', 'prompt' or 'force'. The app shows a prompt or blocks itself
        on `force`; with `off` (or a version at/above the minimum) it does nothing.
        """
        policy = self.get()
        update = "none"
        if policy["mode"] != "off" and is_older(app_version, policy["min_version"]):
            update = policy["mode"]
        return {
            "update": update,
            "min_version": policy["min_version"],
            "notes": policy["notes"],
            "download_url": policy["download_url"],
        }

    def set_play_latest(self, version: str) -> None:
        """Stores what "Refresh from Play" last read (the newest published versionCode).

        Creates the policy row if there is none yet (mode stays off): the value is
        shown on the settings page, not enforced by itself.
        """
        self._conn.execute(
            """
            INSERT INTO app_policy (id, mode, play_latest, play_checked_at)
            VALUES (1, 'off', ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                play_latest = excluded.play_latest,
                play_checked_at = excluded.play_checked_at
            """,
            (version.strip()[:40], _now_iso()),
        )

    def record_version(self, device_id: int, app_version: str | None) -> None:
        """Stores the version a device just reported. Empty/unknown leaves the old one."""
        version = (app_version or "").strip()[:40]
        if not version:
            return
        self._conn.execute("UPDATE devices SET app_version = ? WHERE id = ?", (version, device_id))
