import re
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app import billing, signup
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key
from app.mailer import LogMailer, SmtpMailer, mailer_from_settings, parse_sender
from app.main import create_app
from app.payments import create_shop


class Outbox:
    def __init__(self, fail: bool = False):
        self.sent: list[tuple[str, str, str]] = []
        self.fail = fail

    def send(self, to: str, subject: str, body: str) -> None:
        if self.fail:
            raise OSError("smtp down")
        self.sent.append((to, subject, body))

    def last_code(self) -> str:
        return re.search(r"\b(\d{6})\b", self.sent[-1][1]).group(1)


def make(tmp_path, *, enabled=True, outbox=None):
    outbox = outbox if outbox is not None else Outbox()
    settings = Settings(
        app_version="t",
        db_path=str(tmp_path / "hub.sqlite3"),
        encryption_key=new_encryption_key(),
        email_signup=enabled,
    )
    return create_app(settings, mail=outbox), outbox, settings.db_path


START = {"email": " Amina@Example.com ", "shop_name": "Mama Njeri", "owner_name": "Amina"}


def test_code_by_email_creates_a_verified_shop(tmp_path):
    app, outbox, db_path = make(tmp_path)
    with TestClient(app) as client:
        r = client.post("/v1/signup/start", json=START)
        assert r.status_code == 202 and r.json() == {"sent": True, "expires_in": 900}
        to, subject, body = outbox.sent[0]
        assert to == "amina@example.com" and "Mama Njeri" in body
        code = outbox.last_code()

        r = client.post("/v1/signup/verify", json={"email": "amina@example.com", "code": code})
        assert r.status_code == 201
        key = r.json()["api_key"]
        assert r.json()["subscription"]["status"] == "trial"
        assert client.get("/v1/shop", headers={"X-Api-Key": key}).json()["name"] == "Mama Njeri"

        # The code works once.
        again = client.post("/v1/signup/verify", json={"email": "amina@example.com", "code": code})
        assert again.status_code == 400

    conn = connect(db_path)
    shop = conn.execute("SELECT * FROM shops").fetchone()
    assert shop["owner_email"] == "amina@example.com"
    assert shop["owner_email_verified_at"] is not None
    assert shop["owner_name"] == "Amina"
    # Only a hash of the code is stored.
    assert code not in "\n".join(conn.iterdump())
    conn.close()


def test_closed_and_not_set_up(tmp_path):
    app, _, _ = make(tmp_path, enabled=False)
    with TestClient(app) as client:
        assert client.post("/v1/signup/start", json=START).status_code == 403
    no_mail = Settings(
        app_version="t",
        db_path=str(tmp_path / "b.sqlite3"),
        encryption_key=new_encryption_key(),
        email_signup=True,
    )
    with TestClient(create_app(no_mail)) as client:
        assert client.post("/v1/signup/start", json=START).status_code == 503


def test_wrong_codes_are_limited(tmp_path):
    app, outbox, _ = make(tmp_path)
    with TestClient(app) as client:
        client.post("/v1/signup/start", json=START)
        code = outbox.last_code()
        wrong = "000000" if code != "000000" else "111111"
        for _ in range(signup.MAX_ATTEMPTS):
            r = client.post("/v1/signup/verify", json={"email": START["email"], "code": wrong})
            assert r.status_code == 400 and "wrong" in r.json()["detail"]
        # Even the right code is refused now.
        r = client.post("/v1/signup/verify", json={"email": START["email"], "code": code})
        assert r.status_code == 429
        assert (
            client.post("/v1/signup/verify", json={"email": "x@y.z", "code": "12"}).status_code
            == 422
        )


def test_a_new_code_replaces_the_old_one(tmp_path):
    app, outbox, _ = make(tmp_path)
    with TestClient(app) as client:
        client.post("/v1/signup/start", json=START)
        first = outbox.last_code()
        client.post("/v1/signup/start", json=START)
        second = outbox.last_code()
        if first != second:
            r = client.post("/v1/signup/verify", json={"email": START["email"], "code": first})
            assert r.status_code == 400
        r = client.post("/v1/signup/verify", json={"email": START["email"], "code": second})
        assert r.status_code == 201


def test_codes_are_capped_per_email_and_bad_input_refused(tmp_path):
    app, outbox, _ = make(tmp_path)
    with TestClient(app) as client:
        for _ in range(signup.CODES_PER_EMAIL_PER_HOUR):
            assert client.post("/v1/signup/start", json=START).status_code == 202
        r = client.post("/v1/signup/start", json=START)
        assert r.status_code == 429
        assert len(outbox.sent) == signup.CODES_PER_EMAIL_PER_HOUR
        bad = client.post("/v1/signup/start", json=START | {"email": "not-an-email"})
        assert bad.status_code == 400


def test_expired_code_and_overall_cap(tmp_path):
    conn = connect(str(tmp_path / "hub.sqlite3"))
    migrate(conn)
    outbox = Outbox()
    signup.start_email_signup(conn, outbox, email="a@b.co", shop_name="S")
    conn.execute(
        "UPDATE signup_codes SET expires_at = ?",
        (billing.iso(billing.now_utc() - timedelta(minutes=1)),),
    )
    with pytest.raises(signup.SignupError, match="expired"):
        signup.verify_email_signup(
            conn, Vault(new_encryption_key()), email="a@b.co", code=outbox.last_code()
        )
    for i in range(signup.CODES_PER_HOUR - 1):
        signup.start_email_signup(conn, outbox, email=f"o{i}@b.co", shop_name="S")
    with pytest.raises(signup.SignupError) as e:
        signup.start_email_signup(conn, outbox, email="late@b.co", shop_name="S")
    assert e.value.status == 429
    conn.close()


def test_failed_email_does_not_use_up_the_limit(tmp_path):
    app, outbox, db_path = make(tmp_path, outbox=Outbox(fail=True))
    with TestClient(app) as client:
        r = client.post("/v1/signup/start", json=START)
        assert r.status_code == 502
    conn = connect(db_path)
    assert conn.execute("SELECT COUNT(*) FROM signup_codes").fetchone()[0] == 0
    conn.close()


@pytest.mark.parametrize(
    "raw, header, address",
    [
        ("a@x.co", "a@x.co", "a@x.co"),
        ("Duka POS <a@x.co>", "Duka POS <a@x.co>", "a@x.co"),
        ("Duka POS a@x.co", "Duka POS <a@x.co>", "a@x.co"),
        ('"Duka POS" <a@x.co>', "Duka POS <a@x.co>", "a@x.co"),
    ],
)
def test_sender_forms(raw, header, address):
    assert parse_sender(raw) == (header, address)


def test_sender_without_address_is_refused():
    with pytest.raises(ValueError):
        parse_sender("Duka POS")


def test_mailer_choice():
    base = Settings(app_version="t", db_path=":memory:")
    assert mailer_from_settings(base) is None
    assert isinstance(
        mailer_from_settings(Settings(**vars(base) | {"email_backend": "log"})), LogMailer
    )
    smtp = Settings(
        **vars(base) | {"email_backend": "smtp", "smtp_host": "smtp.x", "smtp_from": "a@x.co"}
    )
    assert isinstance(mailer_from_settings(smtp), SmtpMailer)
    assert mailer_from_settings(Settings(**vars(base) | {"email_backend": "smtp"})) is None


def test_v9_database_upgrades_to_v10(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in range(1, 10):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 10
    row = conn.execute("SELECT name, owner_email_verified_at FROM shops").fetchone()
    assert tuple(row) == ("Old Shop", None)
    assert conn.execute("SELECT COUNT(*) FROM signup_codes").fetchone()[0] == 0
    conn.close()
