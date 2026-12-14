"""Entry point of the Duka POS Hub (FastAPI).

Phase 0 only exposes GET /healthz. Uptime monitors and the deploy workflow
call it to check the Hub is alive. It is public (no API key), so it must
never reveal anything sensitive: just "ok" and the version.
"""

from fastapi import FastAPI

from app.config import Settings, load_settings


def create_app(settings: Settings | None = None) -> FastAPI:
    """App factory: tests pass their own Settings, production reads env vars."""
    settings = settings or load_settings()
    app = FastAPI(title="Duka POS Hub", version=settings.app_version)

    @app.get("/healthz")
    def healthz() -> dict[str, str]:
        return {"status": "ok", "version": settings.app_version}

    return app


app = create_app()
