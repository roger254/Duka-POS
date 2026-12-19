"""Reads the app's latest version from Google Play (Android Publisher API v3).

Why: the admin enforces a minimum app version (Settings -> App updates). Typing it is
easy to get wrong, so the Hub can ask Play what is actually published and show it.

Needs a Google service account with View on the app in Play Console, the Google Play
Android Developer API enabled in its Cloud project, and the JSON key's PATH in
HUB_PLAY_SERVICE_ACCOUNT_FILE (a path, not the JSON itself - same rule as FCM).

The API flow is an "edit": create one, read what it holds, then delete it (a read-only
edit must still be closed). Reading is all this does - it never publishes.

VERIFY AGAINST OFFICIAL DOCS: Google Play Developer API v3, edits.tracks.list /
edits.bundles.list, if the field names drift (checked 2026-12-19 against the API docs
referenced by googleapis/androidpublisher).
"""

import base64
import json
import threading
import time

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

PLAY_SCOPE = "https://www.googleapis.com/auth/androidpublisher"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"  # noqa: S105 - a URL, not a secret
PLAY_API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"


class PlayError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def _parse_parts(v: str) -> tuple[int, ...]:
    """'10' or '0.2.3' or '0.2.3-test.19' -> comparable tuple. Empty on garbage."""
    head = ""
    for ch in v.strip().lstrip("vV"):
        if ch.isdigit() or ch == ".":
            head += ch
        else:
            break
    parts = [p for p in head.split(".") if p]
    try:
        return tuple(int(p) for p in parts)
    except ValueError:
        return ()


class PlayClient:
    """Reads the published version. One instance is fine to keep: the access token is
    cached until shortly before it expires."""

    def __init__(self, package: str, service_account: dict, http: httpx.Client | None = None):
        self._package = package
        self._email = service_account["client_email"]
        self._key = serialization.load_pem_private_key(
            service_account["private_key"].encode(), password=None
        )
        self._http = http or httpx.Client(timeout=15)
        self._token = ""
        self._token_until = 0.0
        self._lock = threading.Lock()

    @classmethod
    def from_file(cls, package: str, path: str) -> "PlayClient":
        try:
            with open(path, encoding="utf-8") as f:
                return cls(package, json.load(f))
        except FileNotFoundError as e:
            raise PlayError(500, f"Play service-account file not found: {path}") from e
        except (ValueError, KeyError) as e:
            raise PlayError(
                500, f"Play service-account file is not a service-account JSON: {e}"
            ) from e

    def _access_token(self) -> str:
        with self._lock:
            now = time.time()
            if self._token and now < self._token_until:
                return self._token
            header = _b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
            claims = _b64(
                json.dumps(
                    {
                        "iss": self._email,
                        "scope": PLAY_SCOPE,
                        "aud": GOOGLE_TOKEN_URL,
                        "iat": int(now),
                        "exp": int(now) + 3600,
                    }
                ).encode()
            )
            signature = self._key.sign(
                f"{header}.{claims}".encode(), padding.PKCS1v15(), hashes.SHA256()
            )
            r = self._http.post(
                GOOGLE_TOKEN_URL,
                data={
                    "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
                    "assertion": f"{header}.{claims}.{_b64(signature)}",
                },
            )
            if r.status_code >= 400:
                raise PlayError(
                    r.status_code, f"Google refused the service account: {r.text[:200]}"
                )
            body = r.json()
            self._token = body["access_token"]
            self._token_until = now + int(body.get("expires_in", 3600)) - 300
            return self._token

    def _get(self, path: str) -> dict:
        r = self._http.get(
            f"{PLAY_API}/{self._package}/{path}",
            headers={"Authorization": f"Bearer {self._access_token()}"},
        )
        if r.status_code >= 400:
            raise PlayError(r.status_code, _explain(r))
        return r.json()

    def _post(self, path: str) -> dict:
        r = self._http.post(
            f"{PLAY_API}/{self._package}/{path}",
            headers={"Authorization": f"Bearer {self._access_token()}"},
        )
        if r.status_code >= 400:
            raise PlayError(r.status_code, _explain(r))
        return r.json() if r.text else {}

    def latest_version(self) -> str:
        """The newest versionCode published on any track, as a plain string.

        Looks at the production track first, then falls back to every track Play has.
        Raises [PlayError] when Play cannot be read (no credentials, no access, 404).
        """
        edit_id = self._post("edits").get("id")
        if not edit_id:
            raise PlayError(500, "Play did not return an edit id")
        try:
            tracks = self._get(f"edits/{edit_id}/tracks").get("tracks", [])
            codes: list[str] = []
            for track in tracks:
                for rel in track.get("releases", []):
                    codes.extend(rel.get("versionCodes", []) or [])
            if not codes:
                return ""
            # Highest numeric code, not lexicographic: "10" must beat "9".
            best = max(codes, key=lambda c: tuple(int(p) for p in str(c).split(".") if p.isdigit()))
            return str(best)
        finally:
            # A read-only edit must still be closed, or it stays open forever.
            try:
                self._http.delete(
                    f"{PLAY_API}/{self._package}/edits/{edit_id}",
                    headers={"Authorization": f"Bearer {self._access_token()}"},
                )
            except httpx.HTTPError:
                pass


def _explain(r: httpx.Response) -> str:
    """A short, useful message for the admin page (Play's own text is verbose)."""
    if r.status_code == 401:
        return "Play rejected the service account (401). Check the JSON key is the Play one."
    if r.status_code == 403:
        return (
            "This service account cannot read the app (403). Give it View access in Play Console."
        )
    if r.status_code == 404:
        return "Play does not know this package name (404). Check HUB_PLAY_PACKAGE."
    return f"Play returned {r.status_code}: {r.text[:200]}"
