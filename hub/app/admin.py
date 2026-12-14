"""Hub admin commands, run on the Hub machine (not over the network).

    python -m app.admin new-encryption-key
    python -m app.admin create-shop "Mama Njeri Hardware"
    python -m app.admin set-daraja 1 --type paybill
    python -m app.admin set-daraja 1 --type till --party-b 5123456
    python -m app.admin rotate-callback-secret 1

set-daraja reads the secrets from environment variables (DARAJA_CONSUMER_KEY,
DARAJA_CONSUMER_SECRET, DARAJA_PASSKEY, DARAJA_SHORTCODE, DARAJA_ENV) so they never
appear on the command line or in shell history. The Hub's own settings (HUB_DB_PATH,
HUB_ENCRYPTION_KEY) are read the same way.
"""

import argparse
import os
import sys

from app.config import load_settings
from app.db import connect, migrate
from app.keys import Vault, new_encryption_key
from app.payments import create_shop, rotate_callback_secret, set_daraja


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m app.admin")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("new-encryption-key", help="print a new HUB_ENCRYPTION_KEY")
    shop = sub.add_parser("create-shop", help="add a shop and print its API key once")
    shop.add_argument("name")
    dj = sub.add_parser("set-daraja", help="save a shop's M-Pesa account (secrets from env vars)")
    dj.add_argument("shop_id", type=int)
    dj.add_argument("--type", choices=["paybill", "till"], required=True)
    dj.add_argument("--party-b", help="till number (till only; a paybill pays itself)")
    rot = sub.add_parser(
        "rotate-callback-secret", help="give a shop a new M-Pesa callback URL secret"
    )
    rot.add_argument("shop_id", type=int)
    args = parser.parse_args(argv)

    if args.command == "new-encryption-key":
        print(new_encryption_key())
        return 0

    settings = load_settings()
    vault = Vault(settings.encryption_key)
    conn = connect(settings.db_path)
    try:
        migrate(conn)
        if args.command == "create-shop":
            shop_id, api_key = create_shop(conn, vault, args.name)
            print(f"Shop {shop_id} created.")
            print("API key (shown ONCE; enter it in the till's Hub settings, then forget it):")
            print(api_key)
            return 0

        if args.command == "rotate-callback-secret":
            if not rotate_callback_secret(conn, vault, args.shop_id):
                print(f"Shop {args.shop_id} not found.", file=sys.stderr)
                return 2
            print(f"Callback secret rotated for shop {args.shop_id}.")
            return 0

        env = {
            k: os.environ.get(k, "").strip()
            for k in (
                "DARAJA_ENV",
                "DARAJA_SHORTCODE",
                "DARAJA_CONSUMER_KEY",
                "DARAJA_CONSUMER_SECRET",
                "DARAJA_PASSKEY",
            )
        }
        missing = [k for k, v in env.items() if not v]
        if missing:
            print("Missing environment variables: " + ", ".join(missing), file=sys.stderr)
            return 2
        if args.type == "till" and not args.party_b:
            print("--party-b (the till number) is required for a till", file=sys.stderr)
            return 2
        set_daraja(
            conn,
            vault,
            args.shop_id,
            environment=env["DARAJA_ENV"],
            account_type=args.type,
            shortcode=env["DARAJA_SHORTCODE"],
            party_b=args.party_b or env["DARAJA_SHORTCODE"],
            consumer_key=env["DARAJA_CONSUMER_KEY"],
            consumer_secret=env["DARAJA_CONSUMER_SECRET"],
            passkey=env["DARAJA_PASSKEY"],
        )
        print(
            f"M-Pesa ({args.type}, {env['DARAJA_ENV']}) saved for shop {args.shop_id}. "
            "Secrets are encrypted."
        )
        return 0
    finally:
        conn.close()


if __name__ == "__main__":
    sys.exit(main())
