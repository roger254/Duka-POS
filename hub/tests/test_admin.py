from app import admin
from app.db import connect
from app.keys import Vault, new_encryption_key, token_hash


def test_create_shop_and_set_daraja_from_env(tmp_path, monkeypatch, capsys):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    monkeypatch.setenv("HUB_DB_PATH", db_path)
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", key)

    assert admin.main(["create-shop", "Duka Moja"]) == 0
    api_key = capsys.readouterr().out.strip().splitlines()[-1]
    assert api_key.startswith("dk_")

    # Secrets missing -> refuses, names them.
    for name in (
        "DARAJA_ENV",
        "DARAJA_SHORTCODE",
        "DARAJA_CONSUMER_KEY",
        "DARAJA_CONSUMER_SECRET",
        "DARAJA_PASSKEY",
    ):
        monkeypatch.delenv(name, raising=False)
    assert admin.main(["set-daraja", "1", "--type", "paybill"]) == 2
    assert "DARAJA_PASSKEY" in capsys.readouterr().err

    for name, value in {
        "DARAJA_ENV": "sandbox",
        "DARAJA_SHORTCODE": "174379",
        "DARAJA_CONSUMER_KEY": "ck",
        "DARAJA_CONSUMER_SECRET": "cs",
        "DARAJA_PASSKEY": "pk",
    }.items():
        monkeypatch.setenv(name, value)
    assert admin.main(["set-daraja", "1", "--type", "till"]) == 2  # till number needed
    assert admin.main(["set-daraja", "1", "--type", "till", "--party-b", "5123456"]) == 0
    out = capsys.readouterr().out
    assert "pk" not in out and "cs" not in out.replace("Secrets", "")

    conn = connect(db_path)
    shop = conn.execute("SELECT api_key_hash FROM shops").fetchone()
    assert shop[0] == token_hash(api_key)
    cfg = conn.execute("SELECT party_b, passkey_enc FROM daraja_configs").fetchone()
    assert cfg[0] == "5123456" and Vault(key).open(cfg[1]) == "pk"
    conn.close()


def test_new_encryption_key_prints_a_usable_key(capsys):
    assert admin.main(["new-encryption-key"]) == 0
    Vault(capsys.readouterr().out.strip())  # raises if not a valid key


def test_rotate_callback_secret(tmp_path, monkeypatch, capsys):
    key = new_encryption_key()
    db_path = str(tmp_path / "hub.sqlite3")
    monkeypatch.setenv("HUB_DB_PATH", db_path)
    monkeypatch.setenv("HUB_ENCRYPTION_KEY", key)

    assert admin.main(["create-shop", "Duka Moja"]) == 0
    conn = connect(db_path)
    before = conn.execute(
        "SELECT callback_secret_hash, callback_secret_enc FROM shops WHERE id = 1"
    ).fetchone()

    assert admin.main(["rotate-callback-secret", "99"]) == 2
    assert "not found" in capsys.readouterr().err

    assert admin.main(["rotate-callback-secret", "1"]) == 0
    out = capsys.readouterr().out
    assert "cb_" not in out  # never printed

    after = conn.execute(
        "SELECT callback_secret_hash, callback_secret_enc FROM shops WHERE id = 1"
    ).fetchone()
    new_secret = Vault(key).open(after["callback_secret_enc"])
    assert after["callback_secret_hash"] != before["callback_secret_hash"]
    assert after["callback_secret_hash"] == token_hash(new_secret)
    conn.close()
