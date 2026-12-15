"""Run the Hub on your own PC with settings from hub/.env (development only).

    python -m app.local serve --public-url https://<tunnel>.trycloudflare.com
    python -m app.local admin create-shop "Test Duka"
    python -m app.local admin set-daraja 1 --type paybill

Docker/production never use this: there the settings are real environment variables.

What it does before handing over to uvicorn / the admin CLI:
  * copies hub/.env into os.environ (placeholders like <...> are skipped; values are
    never printed);
  * if HUB_ENCRYPTION_KEY is missing, makes one and appends it to hub/.env
    (git-ignored) - keep it: it unlocks the stored M-Pesa keys;
  * puts the database in hub/.local/hub.sqlite3 (git-ignored) unless .env says otherwise.
"""

import os
import sys
from pathlib import Path

from app.keys import new_encryption_key

HUB_DIR = Path(__file__).resolve().parent.parent
ENV_FILE = HUB_DIR / ".env"


def load_env(env_file: Path = ENV_FILE) -> list[str]:
    """Loads KEY=VALUE lines into os.environ. Returns the names loaded (not values)."""
    if not env_file.exists():
        raise SystemExit("hub/.env not found: copy hub/.env.example to hub/.env and fill it in.")
    names = []
    for line in env_file.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        name, value = (part.strip() for part in line.split("=", 1))
        value = value.strip("'\"")
        if not name.isidentifier() or (value.startswith("<") and value.endswith(">")):
            continue
        os.environ[name] = value
        names.append(name)

    if not os.environ.get("HUB_ENCRYPTION_KEY"):
        key = new_encryption_key()
        with env_file.open("a", encoding="utf-8") as f:
            f.write(f"\nHUB_ENCRYPTION_KEY={key}\n")
        os.environ["HUB_ENCRYPTION_KEY"] = key
        names.append("HUB_ENCRYPTION_KEY (new, saved in hub/.env)")
    db_path = os.environ.get("HUB_DB_PATH", "")
    if not db_path or db_path.startswith("/data/"):
        os.environ["HUB_DB_PATH"] = str(HUB_DIR / ".local" / "hub.sqlite3")
    return names


def main(argv: list[str]) -> int:
    if not argv or argv[0] not in ("serve", "admin"):
        print(__doc__)
        return 2
    names = load_env()
    print(f"Loaded from hub/.env: {', '.join(names)}. Database: {os.environ['HUB_DB_PATH']}")

    if argv[0] == "admin":
        from app import admin

        return admin.main(argv[1:])

    if len(argv) != 3 or argv[1] != "--public-url":
        print("usage: python -m app.local serve --public-url https://...", file=sys.stderr)
        return 2
    os.environ["HUB_PUBLIC_URL"] = argv[2]
    import uvicorn

    # 127.0.0.1 only: the outside world reaches the Hub through the tunnel, not the LAN.
    uvicorn.run("app.main:app", host="127.0.0.1", port=8000)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
