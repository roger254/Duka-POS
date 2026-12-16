"""Hub admin commands, run on the Hub machine (not over the network).

    python -m app.admin new-encryption-key
    python -m app.admin create-shop "Mama Njeri Hardware"
    python -m app.admin set-daraja 1 --type paybill
    python -m app.admin set-daraja 1 --type till --party-b 5123456
    python -m app.admin rotate-callback-secret 1
    python -m app.admin ncba-ipn 1
    python -m app.admin new-licence-key
    python -m app.admin subscription 1
    python -m app.admin extend 1 --days 30 --note "launch offer"
    python -m app.admin suspend 1      (and: resume 1)
    python -m app.admin create-admin you@example.com   (dashboard login; asks for a password)

set-daraja reads the secrets from environment variables (DARAJA_CONSUMER_KEY,
DARAJA_CONSUMER_SECRET, DARAJA_PASSKEY, DARAJA_SHORTCODE, DARAJA_ENV) so they never
appear on the command line or in shell history. The Hub's own settings (HUB_DB_PATH,
HUB_ENCRYPTION_KEY) are read the same way.

ncba-ipn makes new NCBA payment notification credentials (URL, Username, Password,
Secret Key) and prints them ONCE, for the signed letter to NCBA. It needs HUB_PUBLIC_URL.
"""

import argparse
import getpass
import os
import sys

from app import admin_auth, billing
from app.config import load_settings
from app.db import connect, migrate
from app.keys import Vault, new_encryption_key
from app.ncba import set_ipn_credentials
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
    ipn = sub.add_parser("ncba-ipn", help="new NCBA payment notification credentials, printed once")
    ipn.add_argument("shop_id", type=int)
    sub.add_parser("new-licence-key", help="print a new HUB_LICENCE_SIGNING_KEY and its public key")
    show = sub.add_parser("subscription", help="show a shop's subscription")
    show.add_argument("shop_id", type=int)
    ext = sub.add_parser("extend", help="give a shop free days (recorded as an admin extension)")
    ext.add_argument("shop_id", type=int)
    ext.add_argument("--days", type=int, required=True)
    ext.add_argument("--note")
    for name in ("suspend", "resume"):
        sp = sub.add_parser(name, help=f"{name} a shop's subscription")
        sp.add_argument("shop_id", type=int)
    adm = sub.add_parser("create-admin", help="add a dashboard login (password + authenticator)")
    adm.add_argument("email")
    args = parser.parse_args(argv)

    if args.command == "new-encryption-key":
        print(new_encryption_key())
        return 0

    if args.command == "new-licence-key":
        private, public = billing.new_licence_keypair()
        print("HUB_LICENCE_SIGNING_KEY (server .env only, never in git or chat):")
        print(private)
        print("Public key (goes into the app build, safe to share):")
        print(public)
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

        if args.command == "create-admin":
            # getpass: the password is typed, never on the command line or in shell history.
            password = getpass.getpass("New admin password (12+ characters): ")
            if password != getpass.getpass("Again: "):
                print("The passwords did not match.", file=sys.stderr)
                return 2
            try:
                secret = admin_auth.create_admin(conn, vault, args.email, password)
            except admin_auth.AdminAuthError as e:
                print(e.message, file=sys.stderr)
                return 2
            print(f"Admin {args.email} created. In your authenticator app, add an account")
            print("with this setup key (shown ONCE, keep it in your password manager too):")
            print(secret)
            print("Or open this link on the phone that has the authenticator app:")
            print(admin_auth.totp_uri(secret, args.email))
            return 0

        if args.command in ("subscription", "extend", "suspend", "resume"):
            if conn.execute("SELECT 1 FROM shops WHERE id = ?", (args.shop_id,)).fetchone() is None:
                print(f"Shop {args.shop_id} not found.", file=sys.stderr)
                return 2
            if args.command == "extend":
                try:
                    billing.extend(
                        conn,
                        args.shop_id,
                        source="admin",
                        reference=billing.admin_reference(),
                        days=args.days,
                        note=args.note,
                    )
                except billing.BillingError as e:
                    print(e.message, file=sys.stderr)
                    return 2
            elif args.command in ("suspend", "resume"):
                billing.set_suspended(conn, args.shop_id, args.command == "suspend")
            state = billing.status(conn, args.shop_id)
            print(
                f"Shop {args.shop_id}: {state['status']}, plan {state['plan'] or '-'}, "
                f"paid until {state['paid_until']}, grace until {state['grace_until']}, "
                f"up to {state['max_devices']} devices"
            )
            return 0

        if args.command == "ncba-ipn":
            if not settings.public_url.startswith("https://"):
                print("HUB_PUBLIC_URL must be set to the Hub's https:// address", file=sys.stderr)
                return 2
            creds = set_ipn_credentials(conn, vault, args.shop_id, settings.public_url)
            if creds is None:
                print(f"Shop {args.shop_id} not found.", file=sys.stderr)
                return 2
            print(f"NCBA notification details for shop {args.shop_id} (shown ONCE).")
            print("Copy them onto the signed letter to NCBA and into your password manager.")
            print("Running this again replaces them (NCBA would need a new letter).")
            print(f"Endpoint/URL: {creds['url']}")
            print(f"Username:     {creds['username']}")
            print(f"Password:     {creds['password']}")
            print(f"Secret Key:   {creds['secret_key']}")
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
