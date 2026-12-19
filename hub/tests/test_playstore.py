"""The Play "latest version" lookup: parsing the API response, and the refresh button."""

import json

import pytest

from app.playstore import PlayClient, PlayError


class _Response:
    def __init__(self, status: int, body):
        self.status_code = status
        self._body = body
        self.text = body if isinstance(body, str) else json.dumps(body)

    def json(self):
        return self._body

    def raise_for_status(self):
        if self.status_code >= 400:
            raise AssertionError(f"fake http: raise_for_status on {self.status_code}")


class _Http:
    """httpx.Client-shaped stand-in. The token endpoint is always answered, so a test
    only has to describe the Play calls it cares about."""

    def __init__(self, handler):
        self._handler = handler
        self.calls: list[tuple[str, str]] = []

    def post(self, url, **kw):
        self.calls.append(("POST", url))
        if url.endswith("/token"):
            return _Response(200, {"access_token": "t", "expires_in": 3600})
        return self._answer("POST", url)

    def get(self, url, **kw):
        self.calls.append(("GET", url))
        return self._answer("GET", url)

    def delete(self, url, **kw):
        self.calls.append(("DELETE", url))
        return self._answer("DELETE", url)

    def _answer(self, method, url):
        status, body = self._handler(method, url)
        return _Response(status, body)


def _key() -> str:
    # A throwaway RSA key: only used to sign a JWT the fake token endpoint ignores.
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    priv = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    return priv.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode()


_KEY = _key()


def _client(handler) -> tuple[PlayClient, _Http]:
    http = _Http(handler)
    return PlayClient(
        "ke.dukapos.duka_pos", {"client_email": "x@y", "private_key": _KEY}, http=http
    ), http


def test_latest_version_picks_the_highest_numeric_code_across_tracks():
    def handler(method, url):
        if method == "POST" and url.endswith("/edits"):
            return 200, {"id": "edit-1"}
        if url.endswith("/edits/edit-1/tracks"):
            return 200, {
                "tracks": [
                    {"track": "internal", "releases": [{"versionCodes": ["9"]}]},
                    {"track": "production", "releases": [{"versionCodes": ["10"]}]},
                ]
            }
        if method == "DELETE":
            return 204, None
        raise AssertionError(f"unexpected {method} {url}")

    client, http = _client(handler)
    assert client.latest_version() == "10"  # 10 beats 9 (not the string order)
    # The read-only edit was closed again.
    assert any(m == "DELETE" for m, _ in http.calls)


def test_latest_version_is_empty_when_play_has_no_releases():
    def handler(method, url):
        if method == "POST" and url.endswith("/edits"):
            return 200, {"id": "edit-1"}
        if url.endswith("/tracks"):
            return 200, {"tracks": []}
        return 204, None

    client, _ = _client(handler)
    assert client.latest_version() == ""


def test_a_403_is_explained_for_the_admin_page():
    def handler(method, url):
        return 403, {}

    client, _ = _client(handler)
    with pytest.raises(PlayError) as e:
        client.latest_version()
    assert "403" in e.value.message and "View access" in e.value.message


def test_missing_credentials_file_is_refused_clearly(tmp_path):
    with pytest.raises(PlayError) as e:
        PlayClient.from_file("ke.dukapos.duka_pos", str(tmp_path / "nope.json"))
    assert "not found" in e.value.message
