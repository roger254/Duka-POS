# Secrets register

**Placeholders only. Never paste a real value into this file, into code, or into git.**

Where secrets live:
- **GitHub Actions secrets**: repo → Settings → Secrets and variables → Actions.
- **Hub server**: `hub/.env` on the VPS only (copied from `hub/.env.example`), file mode `600`.
- **Client app**: OS secure store (Windows Credential Locker / macOS+iOS Keychain / Android Keystore)
  via a secure-storage package (chosen in Phase 1, VERIFY on pub.dev).

| Secret | Placeholder | Lives in | Used by | How to create | Phase |
|---|---|---|---|---|---|
| Android upload keystore (base64) | `<ANDROID_KEYSTORE_BASE64>` | GitHub secret | release.yml | `keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`, then base64 the file. **Back up the .jks offline; losing it complicates Play updates.** | 0 (optional until first release) |
| Keystore password | `<ANDROID_KEYSTORE_PASSWORD>` | GitHub secret | release.yml | chosen when running keytool | 0 |
| Key alias | `<ANDROID_KEY_ALIAS>` | GitHub secret | release.yml | e.g. `upload` | 0 |
| Key password | `<ANDROID_KEY_PASSWORD>` | GitHub secret | release.yml | chosen when running keytool | 0 |
| Licence signing key | `<HUB_LICENCE_SIGNING_KEY>` | server `hub/.env` only (+ password manager) | Hub signs shop licences (Ed25519) | `python -m app.admin new-licence-key` (its public key goes into the app build) | Subscriptions |
| Local upload-key settings | `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`) | your PC only (git-ignored) | `android/app/build.gradle.kts` release signing | write by hand; see "Building for Google Play" below | First Play upload |
| Firebase app config | `android/app/google-services.json` / `<GOOGLE_SERVICES_JSON_BASE64>` | your PC (git-ignored) / GitHub secret later | Google services Gradle plugin | Firebase console → project settings → Android app | Phase 5 |
| Firebase service-account key | `<FCM_SERVICE_ACCOUNT_FILE>` (a path) | `hub/.local/` on a PC, `hub/secrets/` on the server (owner uid 10001) | Hub push sender | Firebase console → Service accounts → Generate new private key | Phase 5 |
| Play service-account JSON | `<PLAY_SERVICE_ACCOUNT_JSON>` | GitHub secret | release.yml | Play Console → API access → service account with release permission. VERIFY AGAINST OFFICIAL DOCS: Google Play Developer API | After first manual Play upload |
| Hub SSH private key | `<HUB_SSH_KEY>` | GitHub secret | deploy-hub.yml | `ssh-keygen -t ed25519 -f hub_deploy` ; put `hub_deploy.pub` in the server's `~/.ssh/authorized_keys` for a non-root deploy user | When VPS exists |
| Hub SSH known_hosts line | `<HUB_SSH_KNOWN_HOSTS>` | GitHub secret | deploy-hub.yml | `ssh-keyscan -t ed25519 <HUB_SSH_HOST>`, compare fingerprint with the VPS console before trusting | When VPS exists |
| Hub SSH host / user | `<HUB_SSH_HOST>` / `<HUB_SSH_USER>` | GitHub secret | deploy-hub.yml | VPS IP and deploy username | When VPS exists |
| Hub deploy path | `<HUB_DEPLOY_PATH>` | GitHub secret | deploy-hub.yml | e.g. `/opt/duka-pos` | When VPS exists |
| Hub public URL | `<HUB_URL>` | GitHub secret | deploy-hub.yml, release.yml | e.g. `https://hub.example.co.ke` | When domain exists |
| Hub domain | `<HUB_DOMAIN>` | `hub/.env` | Caddy | your domain's DNS A record → VPS IP (for now a DuckDNS name, see docs/Hosting_Oracle.md) | When domain exists |
| DuckDNS token | `<DUCKDNS_TOKEN>` | password manager only | updating the DuckDNS IP by hand | duckdns.org account page | Hosting |
| Server read-only GitHub deploy key | `<SERVER_GITHUB_DEPLOY_KEY>` | `~deploy/.ssh/github_deploy` on the server only | `git fetch` on the server | `ssh-keygen -t ed25519`; public half in repo → Settings → Deploy keys (no write access) | Hosting |
| Your SSH key for the server | `<ORACLE_SSH_KEY>` | your PC (`~/.ssh/oracle_hub`) | logging in to the server | `ssh-keygen -t ed25519 -f ~/.ssh/oracle_hub`; public half uploaded when creating the instance | Hosting |
| Hub admin key | `<HUB_ADMIN_KEY>` (plain, CI only) / `<HUB_ADMIN_KEY_HASH>` (server) | GitHub secret / `hub/.env` | release.yml, admin endpoints | random 32+ bytes (`python -c "import secrets; print(secrets.token_urlsafe(32))"`); server stores only the hash | 6 |
| Hub encryption key | `<HUB_ENCRYPTION_KEY>` | `hub/.env` | encrypts `daraja_configs` | generated in Phase 2 (method decided then) | 2 |
| Per-shop API key | `<SHOP_API_KEY>` | client secure store; Hub stores hash only | every Hub call | issued by admin endpoint | 1–6 |
| Daraja consumer key/secret, passkey | `<DARAJA_CONSUMER_KEY>` etc. | Hub DB, encrypted, per shop | M-Pesa | Daraja portal, per shop. VERIFY AGAINST OFFICIAL DOCS: Daraja | 2 |
| Telegram bot token | `<TELEGRAM_BOT_TOKEN>` | `hub/.env` or Hub DB | chat | BotFather | 5 |
n## Building for Google Play (by hand, on your PC)nn1. Upload key: `keytool -genkey -v -keystore $HOME\upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`. Back up the `.jks` offline and the passwords in your password manager.n2. Create `android/key.properties` (git-ignored; forward slashes in the path):n   ```n   storeFile=C:/Users/<you>/upload-keystore.jksn   storePassword=<ANDROID_KEYSTORE_PASSWORD>n   keyAlias=uploadn   keyPassword=<ANDROID_KEY_PASSWORD>n   ```n3. Raise the build number after `+` in `pubspec.yaml` `version:` for every upload (Play refuses a number it has seen).n4. `flutter build appbundle --release` and upload `build/app/outputs/bundle/release/app-release.aab` in Play Console (start with Testing -> Internal testing).nnWithout `key.properties` release builds fall back to the debug key and Gradle warns; Play rejects those uploads.
