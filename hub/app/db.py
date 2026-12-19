"""The Hub's SQLite database and its migrations.

Rule: the schema version lives in SQLite's own `PRAGMA user_version`. Every change
appends a new step to MIGRATIONS (never edit an old one: real databases already ran it).
On startup `migrate()` runs the steps the file hasn't had yet, in order, in one
transaction each. This is the same idea as Flyway (Java) or Alembic (Python).
"""

import sqlite3
from pathlib import Path

MIGRATIONS: list[str] = [
    # v1 (Phase 2b): shops, their M-Pesa settings, and STK push requests.
    """
    CREATE TABLE shops (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
        -- SHA-256 of the shop's API key. The key itself is shown once and never stored.
        api_key_hash TEXT NOT NULL UNIQUE,
        -- The secret in this shop's payment callback URL: its SHA-256 to recognise
        -- incoming callbacks, and encrypted so the Hub can build the URL for Safaricom.
        callback_secret_hash TEXT NOT NULL UNIQUE,
        callback_secret_enc TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)),
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );

    -- One M-Pesa account per shop. Credentials are encrypted (app/keys.py).
    CREATE TABLE daraja_configs (
        shop_id INTEGER PRIMARY KEY REFERENCES shops (id) ON DELETE CASCADE,
        environment TEXT NOT NULL CHECK (environment IN ('sandbox', 'production')),
        account_type TEXT NOT NULL CHECK (account_type IN ('paybill', 'till')),
        -- Paybill: the paybill number. Till: the store (head office) number.
        shortcode TEXT NOT NULL,
        -- Where the money goes: paybill number again, or the till number.
        party_b TEXT NOT NULL,
        consumer_key_enc TEXT NOT NULL,
        consumer_secret_enc TEXT NOT NULL,
        passkey_enc TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );

    CREATE TABLE stk_requests (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id),
        -- The till's own reference for the sale (so a retry can find it).
        sale_ref TEXT NOT NULL CHECK (length(sale_ref) BETWEEN 1 AND 64),
        amount INTEGER NOT NULL CHECK (amount > 0),        -- whole shillings
        phone TEXT NOT NULL,                                -- 2547XXXXXXXX / 2541XXXXXXXX
        merchant_request_id TEXT,
        checkout_request_id TEXT UNIQUE,
        status TEXT NOT NULL DEFAULT 'pending'
            CHECK (status IN ('pending', 'paid', 'failed', 'cancelled')),
        result_code INTEGER,
        result_desc TEXT,
        mpesa_receipt TEXT,
        paid_amount INTEGER,
        paid_phone TEXT,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    CREATE INDEX stk_requests_shop_idx ON stk_requests (shop_id, created_at);

    -- Callbacks we could not match to a request (kept for the owner to sort out).
    CREATE TABLE unmatched_payments (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER REFERENCES shops (id),
        checkout_request_id TEXT,
        body TEXT NOT NULL,
        received_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    """,
    # v2 (multi-device Phase 2): registered devices and one-time join invites.
    """
    CREATE TABLE devices (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id) ON DELETE CASCADE,
        name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 60),
        device_type TEXT NOT NULL CHECK (device_type IN ('till', 'phone')),
        receipt_prefix TEXT NOT NULL,
        -- SHA-256 of the device's token. The token is returned once on redeem and never stored.
        token_hash TEXT NOT NULL UNIQUE,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        last_seen_at TEXT,
        revoked_at TEXT
    );
    CREATE INDEX devices_shop_idx ON devices (shop_id, revoked_at);

    CREATE TABLE invites (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id) ON DELETE CASCADE,
        staff_name TEXT NOT NULL CHECK (length(staff_name) BETWEEN 1 AND 60),
        local_user_id INTEGER,
        device_type TEXT NOT NULL CHECK (device_type IN ('till', 'phone')),
        -- SHA-256 of the 6-digit invite code. Shown once to the owner, never stored plaintext.
        -- Unique only among unused invites, so a code can be issued again once its
        -- old invite is used or (expired and) purged.
        code_hash TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        used_at TEXT,
        used_by_device_id INTEGER REFERENCES devices (id),
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    CREATE INDEX invites_shop_idx ON invites (shop_id, expires_at);
    CREATE UNIQUE INDEX invites_live_code_idx ON invites (code_hash) WHERE used_at IS NULL;

    -- Failed invite redemptions, for rate limiting guesses at the 6-digit codes.
    CREATE TABLE invite_attempts (
        id INTEGER PRIMARY KEY,
        client TEXT NOT NULL,
        attempted_at TEXT NOT NULL
    );
    CREATE INDEX invite_attempts_time_idx ON invite_attempts (attempted_at, client);
    """,
    # v3 (multi-device Phase 3): sync records, and tills that registered themselves.
    """
    ALTER TABLE devices ADD COLUMN self_registered INTEGER NOT NULL DEFAULT 0;

    -- Every synced row of every shop, as JSON. The Hub doesn't need the app's tables in v1.
    -- seq goes up on every accepted insert or change. Devices pull "everything after seq X".
    -- (No semicolons in these comments: _split() cuts the script at every one.)
    CREATE TABLE sync_records (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id) ON DELETE CASCADE,
        entity TEXT NOT NULL,
        uuid TEXT NOT NULL,
        payload TEXT NOT NULL,
        seq INTEGER NOT NULL,
        device_id INTEGER REFERENCES devices (id),
        received_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    CREATE UNIQUE INDEX sync_records_key_idx ON sync_records (shop_id, entity, uuid);
    CREATE UNIQUE INDEX sync_records_seq_idx ON sync_records (shop_id, seq);
    """,
    # v4 (multi-device Phase 4): a phone asks to start a shift, the owner's till decides.
    """
    -- People are known by the uuid they sync with (sync_records entity users).
    -- expires_at is set on approval: the shop's closing time, else midnight.
    CREATE TABLE shift_requests (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id) ON DELETE CASCADE,
        device_id INTEGER NOT NULL REFERENCES devices (id),
        user_uuid TEXT NOT NULL,
        user_name TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'declined', 'revoked')),
        requested_at TEXT NOT NULL,
        expires_at TEXT,
        decided_by_user_uuid TEXT,
        decided_at TEXT
    );
    CREATE INDEX shift_requests_shop_idx ON shift_requests (shop_id, status);
    """,
    # v5 (multi-device Phase 5): push tokens, and wrong PINs when deciding from a phone.
    """
    -- One push token per device, for the person logged in on it. Sending to it needs the
    -- push provider's own credentials, so the token alone is not a secret worth hashing.
    CREATE TABLE push_tokens (
        device_id INTEGER PRIMARY KEY REFERENCES devices (id) ON DELETE CASCADE,
        shop_id INTEGER NOT NULL REFERENCES shops (id) ON DELETE CASCADE,
        user_uuid TEXT NOT NULL,
        token TEXT NOT NULL CHECK (length(token) BETWEEN 1 AND 4096),
        platform TEXT NOT NULL CHECK (platform IN ('android', 'ios', 'windows', 'web')),
        updated_at TEXT NOT NULL
    );
    CREATE INDEX push_tokens_shop_idx ON push_tokens (shop_id);

    -- Wrong PINs typed on a phone to approve a shift, for rate limiting guesses.
    CREATE TABLE pin_attempts (
        id INTEGER PRIMARY KEY,
        device_id INTEGER NOT NULL,
        user_uuid TEXT NOT NULL,
        attempted_at TEXT NOT NULL
    );
    CREATE INDEX pin_attempts_time_idx ON pin_attempts (attempted_at);
    """,
    # v6 (NCBA): payment notifications NCBA pushes for a shop's till or paybill.
    """
    -- What NCBA must send with every notification. The URL secret identifies the shop
    -- (SHA-256 to recognise it, encrypted so the admin command can print the URL again).
    -- The password is only checked, so it is hashed. The secret key is needed in plain
    -- to check each notification's Hash, so it is encrypted.
    CREATE TABLE ncba_configs (
        shop_id INTEGER PRIMARY KEY REFERENCES shops (id) ON DELETE CASCADE,
        url_secret_hash TEXT NOT NULL UNIQUE,
        url_secret_enc TEXT NOT NULL,
        ipn_username TEXT NOT NULL,
        ipn_password_hash TEXT NOT NULL,
        ipn_secret_enc TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );

    -- Every payment a provider told us about, whether or not a till asked for it.
    -- hash_ok = 0 means the Hash did not match (kept, flagged, until NCBA confirms the
    -- formula for every payment type). Never holds the Username or Password sent.
    CREATE TABLE received_payments (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id),
        provider TEXT NOT NULL CHECK (provider IN ('ncba')),
        trans_id TEXT NOT NULL CHECK (length(trans_id) BETWEEN 1 AND 40),
        ft_ref TEXT,
        trans_type TEXT,
        amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
        short_code TEXT,
        bill_ref TEXT,
        narrative TEXT,
        phone TEXT,
        payer_name TEXT,
        trans_time TEXT,
        hash_ok INTEGER NOT NULL CHECK (hash_ok IN (0, 1)),
        received_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        UNIQUE (provider, trans_id)
    );
    CREATE INDEX received_payments_shop_idx ON received_payments (shop_id, received_at);
    """,
    # v7 (subscriptions): plans, billing settings, each shop's subscription, payment ledger.
    """
    -- Prices in cents. A NULL price means not for sale yet (set it in the dashboard).
    CREATE TABLE plans (
        id INTEGER PRIMARY KEY,
        code TEXT NOT NULL UNIQUE CHECK (length(code) BETWEEN 1 AND 40),
        name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 60),
        period TEXT NOT NULL CHECK (period IN ('month', 'year')),
        price_cents INTEGER CHECK (price_cents IS NULL OR price_cents > 0),
        max_devices INTEGER NOT NULL DEFAULT 3 CHECK (max_devices >= 1),
        play_product_id TEXT,
        active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)),
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    INSERT INTO plans (code, name, period) VALUES ('monthly', 'Monthly', 'month');
    INSERT INTO plans (code, name, period) VALUES ('yearly', 'Yearly', 'year');

    -- Trial length, grace period and trial device limit, changed in the dashboard.
    CREATE TABLE billing_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    INSERT INTO billing_settings (key, value) VALUES ('trial_days', '30');
    INSERT INTO billing_settings (key, value) VALUES ('grace_days', '7');
    INSERT INTO billing_settings (key, value) VALUES ('trial_max_devices', '3');

    -- paid_until is the end of the trial or of the last paid period.
    CREATE TABLE subscriptions (
        shop_id INTEGER PRIMARY KEY REFERENCES shops (id) ON DELETE CASCADE,
        plan_id INTEGER REFERENCES plans (id),
        paid_until TEXT NOT NULL,
        on_trial INTEGER NOT NULL CHECK (on_trial IN (0, 1)),
        suspended INTEGER NOT NULL DEFAULT 0 CHECK (suspended IN (0, 1)),
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    -- Shops that exist before this version start a fresh trial.
    INSERT INTO subscriptions (shop_id, paid_until, on_trial)
        SELECT id, strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '+30 days'), 1 FROM shops;

    -- Append-only: every payment or free extension, with the period it bought.
    -- (source, reference) is unique so a repeated M-Pesa or Play notice cannot pay twice.
    CREATE TABLE subscription_payments (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id),
        source TEXT NOT NULL CHECK (source IN ('mpesa', 'card', 'play', 'admin')),
        reference TEXT NOT NULL CHECK (length(reference) BETWEEN 1 AND 120),
        amount_cents INTEGER NOT NULL CHECK (amount_cents >= 0),
        plan_id INTEGER REFERENCES plans (id),
        period_from TEXT NOT NULL,
        period_to TEXT NOT NULL,
        note TEXT,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        UNIQUE (source, reference)
    );
    CREATE INDEX subscription_payments_shop_idx ON subscription_payments (shop_id, created_at);
    """,
    # v8 (admin dashboard): admin accounts, sessions, login attempts, audit log.
    """
    -- People who run Duka POS (not shop staff). Password = bcrypt. The authenticator
    -- secret is encrypted. totp_last_step stops a code from being used twice.
    CREATE TABLE admins (
        id INTEGER PRIMARY KEY,
        email TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (length(email) BETWEEN 3 AND 254),
        password_hash TEXT NOT NULL,
        totp_secret_enc TEXT NOT NULL,
        totp_last_step INTEGER NOT NULL DEFAULT 0,
        disabled INTEGER NOT NULL DEFAULT 0 CHECK (disabled IN (0, 1)),
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        last_login_at TEXT
    );

    -- Only the SHA-256 of the session cookie is stored.
    CREATE TABLE admin_sessions (
        token_hash TEXT PRIMARY KEY,
        admin_id INTEGER NOT NULL REFERENCES admins (id) ON DELETE CASCADE,
        csrf TEXT NOT NULL,
        created_at TEXT NOT NULL,
        last_seen_at TEXT NOT NULL,
        expires_at TEXT NOT NULL
    );

    CREATE TABLE admin_login_attempts (
        id INTEGER PRIMARY KEY,
        email TEXT NOT NULL,
        ok INTEGER NOT NULL CHECK (ok IN (0, 1)),
        attempted_at TEXT NOT NULL
    );
    CREATE INDEX admin_login_attempts_time_idx ON admin_login_attempts (attempted_at);

    -- Every change made from the dashboard, and every login.
    CREATE TABLE admin_audit (
        id INTEGER PRIMARY KEY,
        admin_id INTEGER REFERENCES admins (id),
        action TEXT NOT NULL,
        shop_id INTEGER,
        detail TEXT,
        at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    CREATE INDEX admin_audit_time_idx ON admin_audit (at);
    """,
    # v9 (self-service sign-up): who owns a shop and how it was created.
    """
    ALTER TABLE shops ADD COLUMN owner_name TEXT;
    ALTER TABLE shops ADD COLUMN owner_email TEXT;
    ALTER TABLE shops ADD COLUMN owner_phone TEXT;
    -- 'admin' = made with python -m app.admin create-shop, 'app' = signed up from the app.
    ALTER TABLE shops ADD COLUMN signup_source TEXT NOT NULL DEFAULT 'admin'
        CHECK (signup_source IN ('admin', 'app'));
    """,
    # v10: sign-up with an email code.
    """
    -- One row per code sent. Only the SHA-256 of email + code is kept, never the code.
    -- The shop details wait here until the code is confirmed (used_at).
    CREATE TABLE signup_codes (
        id INTEGER PRIMARY KEY,
        email TEXT NOT NULL,
        code_hash TEXT NOT NULL,
        shop_name TEXT NOT NULL CHECK (length(shop_name) BETWEEN 1 AND 80),
        owner_name TEXT,
        owner_phone TEXT,
        created_at TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        used_at TEXT
    );
    CREATE INDEX signup_codes_email ON signup_codes (email, created_at);
    CREATE INDEX signup_codes_created ON signup_codes (created_at);
    -- Set when the owner proved the email is theirs (email sign-up).
    ALTER TABLE shops ADD COLUMN owner_email_verified_at TEXT;
    """,
    # v11: shops paying their Duka POS subscription by M-Pesa (STK to our own paybill or till).
    """
    -- One row per payment prompt. When it is paid in full the subscription is extended
    -- (subscription_payments, source mpesa) and extended_at is set, exactly once.
    CREATE TABLE subscription_stk (
        id INTEGER PRIMARY KEY,
        shop_id INTEGER NOT NULL REFERENCES shops (id),
        plan_id INTEGER NOT NULL REFERENCES plans (id),
        amount INTEGER NOT NULL CHECK (amount > 0),
        phone TEXT NOT NULL,
        merchant_request_id TEXT,
        checkout_request_id TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL DEFAULT 'pending'
            CHECK (status IN ('pending', 'paid', 'failed', 'cancelled')),
        result_code INTEGER,
        result_desc TEXT,
        mpesa_receipt TEXT,
        paid_amount INTEGER,
        extended_at TEXT,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    CREATE INDEX subscription_stk_shop ON subscription_stk (shop_id, created_at);
    """,
    # v12: owners sign in to the billing website (/pay) with a code sent to their email.
    """
    -- Only the SHA-256 of email + code is kept, never the code.
    CREATE TABLE owner_codes (
        id INTEGER PRIMARY KEY,
        email TEXT NOT NULL,
        code_hash TEXT NOT NULL,
        created_at TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        used_at TEXT
    );
    CREATE INDEX owner_codes_email ON owner_codes (email, created_at);
    CREATE INDEX owner_codes_created ON owner_codes (created_at);
    -- Short sessions. Only the hash of the cookie value is kept.
    CREATE TABLE owner_sessions (
        token_hash TEXT PRIMARY KEY,
        email TEXT NOT NULL,
        csrf TEXT NOT NULL,
        created_at TEXT NOT NULL,
        last_seen_at TEXT NOT NULL,
        expires_at TEXT NOT NULL
    );
    """,
    # v13: subscription reminder emails, at most one of each kind per paid period.
    """
    CREATE TABLE subscription_reminders (
        shop_id INTEGER NOT NULL REFERENCES shops(id),
        paid_until TEXT NOT NULL,
        kind TEXT NOT NULL,
        sent_at TEXT NOT NULL,
        PRIMARY KEY (shop_id, paid_until, kind)
    );
    """,
    # v14: records the Hub refused at sync (over the trial product limit, or sales made after
    # the shop went read-only). Lines and payments of a refused sale are refused too.
    """
    CREATE TABLE sync_rejections (
        shop_id INTEGER NOT NULL REFERENCES shops(id),
        entity TEXT NOT NULL,
        uuid TEXT NOT NULL,
        reason TEXT NOT NULL,
        device_id INTEGER,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        PRIMARY KEY (shop_id, entity, uuid)
    );
    """,
    # v15: sales a till made offline (they reached the Hub long after they were made). The
    # owner checks and accepts them (consolidation). They count in reports either way.
    """
    CREATE TABLE offline_sales (
        shop_id INTEGER NOT NULL REFERENCES shops(id),
        sale_uuid TEXT NOT NULL,
        device_id INTEGER,
        made_at TEXT NOT NULL,
        synced_at TEXT NOT NULL,
        accepted_at TEXT,
        PRIMARY KEY (shop_id, sale_uuid)
    );
    CREATE INDEX offline_sales_pending ON offline_sales (shop_id, accepted_at);
    """,
    # v16: which app version each device runs, and the update policy the admin sets.
    # The app sends its version with every sync and a device check-in; the admin sees it
    # per device and can ask (prompt) or make (force) devices to update.
    """
    ALTER TABLE devices ADD COLUMN app_version TEXT;

    -- One row (id = 1) while the admin has a policy on. No row = off: nothing is enforced.
    --   mode       'off' | 'prompt' | 'force'
    --   min_version devices older than this are told to update
    --   notes      what the prompt says (the release notes, kept short)
    --   download_url  where Windows tills fetch the new build (GitHub release asset)
    CREATE TABLE app_policy (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        mode TEXT NOT NULL CHECK (mode IN ('off', 'prompt', 'force')),
        min_version TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        download_url TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
    );
    """,
    # v17: the newest version code Play says is published, filled in by the
    # "Refresh from Play" button so the admin can see it without the Hub calling
    # Play on every page load.
    """
    ALTER TABLE app_policy ADD COLUMN play_latest TEXT NOT NULL DEFAULT '';
    ALTER TABLE app_policy ADD COLUMN play_checked_at TEXT;
    """,
]

LATEST_VERSION = len(MIGRATIONS)


def connect(path: str) -> sqlite3.Connection:
    """Opens the database with foreign keys on and rows readable by column name."""
    if path != ":memory:":
        Path(path).parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path, timeout=10, isolation_level=None)  # autocommit; we BEGIN ourselves
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    return conn


def migrate(conn: sqlite3.Connection) -> int:
    """Brings the file up to LATEST_VERSION. Returns the version it ended at."""
    current = conn.execute("PRAGMA user_version").fetchone()[0]
    if current > LATEST_VERSION:
        raise RuntimeError(f"Database is version {current}, newer than this Hub ({LATEST_VERSION})")
    for version in range(current + 1, LATEST_VERSION + 1):
        conn.execute("BEGIN")
        try:
            for statement in _split(MIGRATIONS[version - 1]):
                conn.execute(statement)
            conn.execute(f"PRAGMA user_version = {version}")  # an int we control, not user input
            conn.execute("COMMIT")
        except Exception:
            conn.execute("ROLLBACK")
            raise
    return LATEST_VERSION


def _split(script: str) -> list[str]:
    """executescript() would COMMIT behind our back; run statements one by one instead."""
    return [s.strip() for s in script.split(";") if s.strip() and not _only_comments(s)]


def _only_comments(s: str) -> bool:
    return all(not line.strip() or line.strip().startswith("--") for line in s.splitlines())
