"""The Hub's recent log lines, kept in memory for the dashboard's Logs page.

`docker compose logs` stays the full record. This keeps the last 2,000 lines from the Hub's
own loggers ("duka_hub.*"), uvicorn's error logger and the requests that failed (HTTP 400 and
up, e.g. a refused sign-up), so problems can be seen from the dashboard without SSH.
Successful requests are left out: devices syncing would push everything else out.
Lost on restart. Our log lines never contain secrets (callback and notification secrets are
masked; credentials are never logged; owner emails are shortened to a***@domain).
"""

import logging
from collections import deque
from datetime import UTC, datetime

MAX_LINES = 2000


class RingHandler(logging.Handler):
    def __init__(self, capacity: int = MAX_LINES):
        super().__init__(level=logging.INFO)
        self.lines: deque[dict] = deque(maxlen=capacity)

    def emit(self, record: logging.LogRecord) -> None:
        if record.name == "uvicorn.access" and not _failed_request(record):
            return
        try:
            self.lines.append(
                {
                    "at": datetime.fromtimestamp(record.created, UTC).strftime(
                        "%Y-%m-%dT%H:%M:%SZ"
                    ),
                    "level": record.levelname,
                    "logger": record.name,
                    "message": record.getMessage()[:2000],
                }
            )
        except Exception:  # noqa: BLE001 - logging must never break the Hub
            self.handleError(record)

    def recent(self, level: str = "", text: str = "", limit: int = 300) -> list[dict]:
        wanted = logging.getLevelName(level.upper()) if level else 0
        if not isinstance(wanted, int):
            wanted = 0
        needle = text.strip().lower()
        out = []
        for line in reversed(self.lines):
            if logging.getLevelName(line["level"]) < wanted:
                continue
            if needle and needle not in line["message"].lower() and needle not in line["logger"]:
                continue
            out.append(line)
            if len(out) >= limit:
                break
        return out


def _failed_request(record: logging.LogRecord) -> bool:
    # uvicorn logs requests as '%s - "%s %s HTTP/%s" %d' with the status code last.
    args = record.args
    return (
        isinstance(args, tuple) and len(args) == 5 and isinstance(args[4], int) and args[4] >= 400
    )


BUFFER = RingHandler()


def install() -> None:
    """Attach once (create_app can run many times in tests)."""
    for name in ("duka_hub", "uvicorn.error", "uvicorn.access"):
        logger = logging.getLogger(name)
        if BUFFER not in logger.handlers:
            logger.addHandler(BUFFER)
