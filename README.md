# Duka POS

Offline-first point of sale for Kenyan shops: inventory, barcode scanning, cash and M-Pesa,
KRA eTIMS filing, owner metrics and customer chat.

| Part | Folder | Stack |
|---|---|---|
| Client app (Windows, macOS, Android, iOS) | project root | Flutter 3 / Dart 3, Riverpod, Drift, Dio |
| Hub (server) | `hub/` | Python 3.12, FastAPI, SQLite, Docker, Caddy |

Start reading at [docs/Guide.md](docs/Guide.md). Secrets: [docs/Secrets.md](docs/Secrets.md).
Accounts and costs: [docs/Accounts.md](docs/Accounts.md).

## Branches

```
feature/<name> ──PR──► development ──PR──► main ──PR──► release
 (all coding)          (untested,          (tested;     (customer
                        for testers)        TEST app)    release)
```

| Branch | What runs on push | Output |
|---|---|---|
| `feature/*`, `development` | `ci.yml` (analyze + tests) | pass/fail only |
| `main` | `test-build.yml` (CI + Windows zip + Android APK) | pre-release `test-v<ver>-b<run>` |
| `release` | `release.yml` (CI + Android APK/AAB, Windows, macOS) | release + tag `v<ver>` (fails if tag exists: bump `version:` in pubspec.yaml) |

Rules: never commit directly to `development`, `main` or `release`; one small commit per sub-step.

## Quick commands

```bash
# Client (Flutter 3.47.5 / Dart 3.13.4)
flutter pub get                 # also generates translations from lib/l10n/*.arb
dart run build_runner build     # code generation (Drift etc.)
flutter analyze
flutter test
flutter run -d windows          # or: -d macos / an Android device id

# Hub
cd hub
python -m venv .venv && .venv/Scripts/activate   # macOS/Linux: source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -v
uvicorn app.main:app --reload                     # then open http://127.0.0.1:8000/healthz
```
