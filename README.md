# Duka POS

Offline-first point of sale for Kenyan shops: inventory, barcode scanning, cash and M-Pesa,
KRA eTIMS filing, owner metrics and customer chat.

| Part | Folder | Stack |
|---|---|---|
| Client app (Windows, macOS, Android, iOS) | project root | Flutter 3 / Dart 3, Riverpod, Drift, Dio |
| Hub (server) | `hub/` | Python 3.12, FastAPI, SQLite, Docker, Caddy |

Start reading at [docs/Guide.md](docs/Guide.md). Secrets: [docs/Secrets.md](docs/Secrets.md).
Accounts and costs: [docs/Accounts.md](docs/Accounts.md).

## Quick commands

```bash
# Client
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze
flutter test

# Hub
cd hub
python -m venv .venv && .venv/Scripts/activate   # macOS/Linux: source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -v
uvicorn app.main:app --reload                     # then open http://127.0.0.1:8000/healthz
```
