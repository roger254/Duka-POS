import pytest
from fastapi.testclient import TestClient

from app import billing, signup
from app.config import Settings
from app.db import MIGRATIONS, _split, connect, migrate
from app.keys import Vault, new_encryption_key, token_hash
from app.main import create_app
from app.payments import create_shop


def make_client(tmp_path, *, open_signup: bool = True):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    app = create_app(
        Settings(app_version="t", db_path=db_path, encryption_key=key, open_signup=open_signup)
    )
    return app, db_path


def test_signup_creates_the_shop_key_and_trial(tmp_path):
    app, db_path = make_client(tmp_path)
    with TestClient(app) as client:
        r = client.post(
            "/v1/signup",
            json={"shop_name": " Mama Njeri ", "owner_name": "Amina", "owner_phone": "0712345678"},
        )
        assert r.status_code == 201
        body = r.json()
        assert body["shop_name"] == "Mama Njeri"
        assert body["subscription"]["status"] == "trial"
        # The key works at once, and only its hash is stored.
        who = client.get("/v1/shop", headers={"X-Api-Key": body["api_key"]})
        assert who.status_code == 200 and who.json()["name"] == "Mama Njeri"
        conn = connect(db_path)
        row = conn.execute("SELECT * FROM shops").fetchone()
        assert row["api_key_hash"] == token_hash(body["api_key"])
        assert body["api_key"] not in "\n".join(conn.iterdump())
        assert (row["owner_name"], row["owner_phone"], row["signup_source"]) == (
            "Amina",
            "0712345678",
            "app",
        )
        conn.close()


def test_signup_is_closed_unless_switched_on(tmp_path):
    app, _ = make_client(tmp_path, open_signup=False)
    with TestClient(app) as client:
        r = client.post("/v1/signup", json={"shop_name": "X"})
        assert r.status_code == 403 and "closed" in r.json()["detail"]


@pytest.mark.parametrize("body", [{"shop_name": ""}, {"shop_name": "x" * 81}, {}])
def test_bad_signups_are_refused(tmp_path, body):
    app, _ = make_client(tmp_path)
    with TestClient(app) as client:
        assert client.post("/v1/signup", json=body).status_code == 422


def test_signups_are_capped_per_hour(tmp_path):
    conn = connect(str(tmp_path / "hub.sqlite3"))
    migrate(conn)
    vault = Vault(new_encryption_key())
    for i in range(signup.MAX_PER_HOUR):
        signup.sign_up(conn, vault, shop_name=f"Shop {i}")
    with pytest.raises(signup.SignupError) as e:
        signup.sign_up(conn, vault, shop_name="One too many")
    assert e.value.status == 429
    # Shops made by the admin command don't count.
    create_shop(conn, vault, "Admin shop")
    assert conn.execute("SELECT COUNT(*) FROM shops").fetchone()[0] == signup.MAX_PER_HOUR + 1
    conn.close()


def test_v8_database_upgrades_to_v9_keeping_shops(tmp_path):
    conn = connect(str(tmp_path / "old.sqlite3"))
    for version in range(1, 9):
        conn.execute("BEGIN")
        for statement in _split(MIGRATIONS[version - 1]):
            conn.execute(statement)
        conn.execute(f"PRAGMA user_version = {version}")
        conn.execute("COMMIT")
    shop_id, _ = create_shop(conn, Vault(new_encryption_key()), "Old Shop")
    assert migrate(conn) >= 9
    row = conn.execute("SELECT signup_source, owner_name FROM shops").fetchone()
    assert tuple(row) == ("admin", None)
    assert billing.status(conn, shop_id)["status"] == "trial"
    conn.close()
