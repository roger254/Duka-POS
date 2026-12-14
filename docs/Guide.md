# Duka POS: the guide (read top to bottom)

This explains every piece of code in the order you should read it. Each phase adds sections.
Comparisons to Java/Python are there to help you map Dart onto what you already know.

---

## Part 0: Foundation (Phase 0)

### 0.1 Repository layout

```
DukaPos/
├─ .github/workflows/   CI/CD (ci.yml, release.yml, deploy-hub.yml)
├─ docs/                this guide, Secrets.md, Accounts.md
├─ hub/                 Python server (FastAPI)
├─ lib/  test/ ...      Flutter app (pending: created with `flutter create`)
├─ CHANGELOG.md
└─ Duka_POS_Task_List.xlsx
```

One repo ("monorepo") holds both the app and the Hub, so one pull request can change an API on
both sides and CI tests them together.

### 0.2 `.gitignore`
Lists files git must never track. The top block is the most important: keystores, `.env`, `key.properties`,
service-account JSON. If one of these ever shows up in `git status`, stop and ask why.

### 0.3 The Hub stub (`hub/`)

Read in this order:

1. **`requirements.txt` / `requirements-dev.txt`**: like a Maven `pom.xml` dependency list.
   Runtime packages are separate from dev tools, so the Docker image stays small. Versions are pinned with `==`
   so every machine installs exactly the same thing.
2. **`app/config.py`**: reads settings from environment variables into a frozen `dataclass`
   (like an immutable Java record). Secrets will arrive this way and never sit in the code.
3. **`app/main.py`**: `create_app()` is an *app factory*. Production calls it with real settings;
   tests call it with fake settings. This is the same idea as constructor injection in Java.
   `@app.get("/healthz")` registers a route, much like `@GetMapping` in Spring.
   `/healthz` is public, so it returns only `status` and `version`.
4. **`tests/test_health.py`**: pytest finds functions named `test_*`. `TestClient` calls the app
   in-process, with no network, so the tests are fast and need no running server.
5. **`pyproject.toml`**: pytest config (where the tests are) and ruff lint rules. `S` = security checks
   (bandit rules), `B` = common bugs.
6. **`Dockerfile`**: builds the server image on Python 3.12 and runs as a non-root user. `/data` is a
   volume, so the SQLite DB survives container rebuilds.
7. **`docker-compose.yml` + `Caddyfile`**: two containers. Caddy faces the internet (ports 80/443) and
   gets HTTPS certificates automatically. The Hub is only reachable through Caddy.
8. **`.env.example`**: template for the real `.env` on the server. The real one is never committed.

Run locally:
```
cd hub
.venv\Scripts\python -m pytest -v
.venv\Scripts\python -m uvicorn app.main:app --reload
```
Then open http://127.0.0.1:8000/healthz.

### 0.4 CI/CD (`.github/workflows/`)

- **`ci.yml`**: runs on every push. Job `hub`: ruff then pytest on Python 3.12. Job `flutter`:
  `pub get` → `build_runner` → `analyze` → `test`. A guard step skips Flutter while `pubspec.yaml`
  doesn't exist. `workflow_call` lets other workflows reuse it, so a release can't skip the tests.
- **`release.yml`**: runs when you push a tag `v*.*.*`. It runs CI, then builds Android (AAB), Windows (zip)
  and macOS (zip). The desktop zips come with a `.sha256` file; in Phase 6 the app will check this hash before
  installing. Steps that need secrets check `env.X != ''` and skip themselves until you add the secret.
- **`deploy-hub.yml`**: manual. It SSHes to the VPS with a *pinned* host key (it refuses an
  impostor server), checks out the exact commit, rebuilds the containers, then polls `/healthz`.

How to diagnose a red CI run: open the run in the GitHub Actions tab, expand the first red step, and read
the last 20 lines. Reproduce the same command locally (they are the same commands as in this guide).

### 0.5 Flutter app (pending)
Added once `flutter create` runs. Covers `pubspec.yaml` (≈ `requirements.txt`), `main.dart`
(entry point, like `public static void main`), `ProviderScope` (Riverpod's container) and the first
widget test.

---

## Later parts
Phase 1 inventory → Phase 2 checkout & M-Pesa → Phase 3 KRA → … → Shipping to the customer.
