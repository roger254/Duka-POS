# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions: [SemVer](https://semver.org/).

## [Unreleased] - Phase 0 (target tag v0.1.0-alpha)

### Added
- Repository layout, `.gitignore` covering secrets, Flutter, Android, iOS and Python.
- Hub stub (`hub/`): FastAPI app factory with public `GET /healthz`, pytest tests, ruff lint,
  Dockerfile (Python 3.12, non-root user), docker-compose with Caddy for HTTPS.
- CI/CD skeleton: `ci.yml` (Hub pytest + ruff, Flutter build_runner/analyze/test on Linux),
  `release.yml` (tag `v*.*.*`: Android/Windows/macOS builds with SHA-256 files, secret-gated
  steps skip themselves), `deploy-hub.yml` (manual SSH deploy with pinned host key + health check).
- Docs: `docs/Guide.md`, `docs/Secrets.md`, `docs/Accounts.md`, task tracker `Duka_POS_Task_List.xlsx`.

### Pending in Phase 0
- Flutter project (`flutter create`) for Windows, macOS, Android (minSdk 24), iOS 13; Riverpod,
  Drift, Dio; Hello World screen and widget test. Blocked until the local Flutter SDK runs.
