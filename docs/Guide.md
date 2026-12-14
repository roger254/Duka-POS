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

Branch flow: `feature/*` → `development` (untested, for testers) → `main` (tested; test app) → `release`
(customers). Everything goes through pull requests; see the table in README.md.

- **`ci.yml`**: runs on pushes to every branch except `main`/`release`, and on pull requests. Job `hub`: ruff then
  pytest on Python 3.12. Job `flutter`: `pub get` → `build_runner` → `analyze` → `test`, pinned to Flutter 3.47.5.
  `workflow_call` lets other workflows reuse it, so a build can never skip the tests.
- **`build.yml`**: a *reusable* workflow (like a shared function). Inputs choose the platforms (APK, AAB, Windows,
  macOS) and the version. Every file gets a `.sha256` next to it; in Phase 6 the app checks this hash before installing.
- **`test-build.yml`**: push to `main` → CI → Windows zip + Android APK → private pre-release
  `test-v<version>-b<run>`. The app shows `0.1.0-test.<run>` so testers can report exactly which build they used.
- **`release.yml`**: push to `release` → reads `version:` from pubspec.yaml → refuses if tag `v<version>` exists
  (you forgot to bump) → CI → all platforms → GitHub Release + tag. Store uploads come later (paid accounts).
  **Android builds are still signed with the debug key**; fine for testers, must change before any Play upload.
- **`deploy-hub.yml`**: manual. It SSHes to the VPS with a *pinned* host key (it refuses an
  impostor server), checks out the exact commit, rebuilds the containers, then polls `/healthz`.

How to diagnose a red CI run: open the run in the GitHub Actions tab, expand the first red step, and read
the last 20 lines. Reproduce the same command locally (they are the same commands as in this guide).

### 0.5 Flutter app

Created with `flutter create --org ke.dukapos --project-name duka_pos --platforms windows,macos,android,ios .`
on Flutter 3.47.5. The platform folders (`android/`, `ios/`, `macos/`, `windows/`) are mostly generated "runner"
projects that host the Dart code; you rarely edit them. The first commit on that branch is the *unmodified*
output, so `git diff` shows exactly what we changed afterwards.

Minimum OS versions (set by Flutter 3.47.5, see `*.pbxproj` and `build.gradle.kts`):
Android API 24 (written explicitly), **iOS 15.0** (Flutter's floor; the plan said 13), macOS 12.0, Windows 10.

Read in this order:

1. **`pubspec.yaml`**: Dart's `requirements.txt` / `pom.xml`. `^3.5.0` means "3.5.0 or newer, below 4.0.0".
   `pubspec.lock` (committed) records the exact versions, like a pip freeze. Packages:
   `flutter_riverpod` (state), `drift` + `drift_flutter` (SQLite), `dio` (HTTP), `path_provider`
   (OS folders such as application support), `intl` + `flutter_localizations` (languages).
   Dev only: `build_runner` + `drift_dev` (code generators), `flutter_lints`.
   `generate: true` makes `flutter pub get` also generate the translation classes.
2. **`analysis_options.yaml`**: settings for `flutter analyze`. `strict-casts`/`strict-inference`/`strict-raw-types`
   make Dart behave more like strict Java generics, so fewer `dynamic` surprises. Generated files are excluded.
3. **`l10n.yaml` + `lib/l10n/app_en.arb`, `app_sw.arb`**: translations as JSON. `app_en.arb` is the template;
   `{version}` is a typed placeholder. Generated `app_localizations*.dart` are git-ignored and rebuilt by `pub get`.
   The Swahili strings are a first draft; have a native speaker review them.
4. **`lib/main.dart`**: `main()` calls `runApp(ProviderScope(child: DukaPosApp()))`. `ProviderScope` is
   Riverpod's container (think: a small dependency-injection container) and must wrap the whole app once.
5. **`lib/src/app_info.dart`**: `String.fromEnvironment('DUKA_VERSION')` is a *compile-time* constant filled by
   `--dart-define`. `appVersionProvider` is a plain `Provider`, the simplest Riverpod type: a value others can read,
   and tests can replace with `overrideWithValue`.
6. **`lib/src/app.dart`**: `DukaPosApp` builds `MaterialApp` (theme, translations, first screen). `const` constructors
   let Flutter skip rebuilding unchanged widgets. The optional `locale` lets tests force a language.
7. **`lib/src/hello_screen.dart`**: a `ConsumerWidget`, a widget that can `ref.watch` providers and rebuilds when
   they change (like an observer in Java, but wired automatically).
8. **`test/app_test.dart`**: `testWidgets` builds the app in a fake screen (no device needed), `pumpAndSettle`
   waits for animations, and `find.text` plus `expect` check what's shown. The last test uses a `ProviderContainer`
   directly, which is how you test providers without any UI.

Commands:
```
flutter pub get
dart run build_runner build
flutter analyze
flutter test
flutter run -d windows
```
Note: build_runner 2.17 removed `--delete-conflicting-outputs`; it now prints a warning and ignores it.
Local Android builds need JDK 17+. Android Studio's bundled JDK works; the `java` on your PATH is 11.

---

## Later parts
Phase 1 inventory → Phase 2 checkout & M-Pesa → Phase 3 KRA → … → Shipping to the customer.
