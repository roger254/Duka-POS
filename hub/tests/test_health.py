from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


def make_client() -> TestClient:
    return TestClient(create_app(Settings(app_version="9.9.9-test", db_path=":memory:")))


def test_healthz_returns_ok_and_version():
    response = make_client().get("/healthz")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "version": "9.9.9-test"}


def test_healthz_needs_no_api_key():
    # No X-Api-Key header at all: must still succeed (uptime monitors have no key).
    response = make_client().get("/healthz", headers={})
    assert response.status_code == 200


def test_unknown_route_is_404():
    assert make_client().get("/does-not-exist").status_code == 404
