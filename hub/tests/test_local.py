import os

from app import local
from app.keys import Vault


def test_load_env_skips_placeholders_and_creates_a_key_once(tmp_path, monkeypatch):
    for name in ("HUB_ENCRYPTION_KEY", "HUB_DB_PATH", "DARAJA_PASSKEY", "DARAJA_SHORTCODE"):
        monkeypatch.delenv(name, raising=False)
    env = tmp_path / ".env"
    env.write_text(
        "# comment\nDARAJA_SHORTCODE=174379\nDARAJA_PASSKEY=<DARAJA_PASSKEY>\nHUB_DB_PATH=/data/x\n"
    )

    names = local.load_env(env)
    assert os.environ["DARAJA_SHORTCODE"] == "174379"
    assert "DARAJA_PASSKEY" not in os.environ  # placeholder skipped
    assert os.environ["HUB_DB_PATH"].endswith("hub.sqlite3")  # server path replaced locally
    key = os.environ["HUB_ENCRYPTION_KEY"]
    Vault(key)  # valid
    assert any(n.startswith("HUB_ENCRYPTION_KEY") for n in names)

    monkeypatch.delenv("HUB_ENCRYPTION_KEY")
    local.load_env(env)
    assert os.environ["HUB_ENCRYPTION_KEY"] == key  # saved, not regenerated
    assert env.read_text().count("HUB_ENCRYPTION_KEY=") == 1


def test_serve_options_tunnel_lan_and_bad_arguments(monkeypatch):
    tunnel = "https://x.trycloudflare.com"
    assert local.serve_options(["--public-url", tunnel]) == ("127.0.0.1", tunnel)
    monkeypatch.setattr(local, "lan_ip", lambda: "192.168.100.22")
    assert local.serve_options(["--lan"]) == ("0.0.0.0", "http://192.168.100.22:8000")  # noqa: S104
    assert local.serve_options([]) is None
    assert local.serve_options(["--public-url"]) is None
    assert local.serve_options(["--lan", "extra"]) is None
