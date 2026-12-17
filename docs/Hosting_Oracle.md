# Hosting the Hub on Oracle Cloud Always Free + DuckDNS

For testing and the first shops, at no cost. Later move to a paid server (ideally in Nairobi) with
your own domain; the same Docker setup works there.

**Secrets rule:** passwords, keys and tokens go only where this guide says (the server's
`hub/.env`, GitHub secrets, your password manager). Never paste them into chat, code or git.
Things that are *not* secret and are fine to share: the server's public IP and the DuckDNS name.

Several provider details below can change; each is marked VERIFY.

---

## 1. Accounts you need
- **Oracle Cloud** (cloud.oracle.com/free): needs a card for identity checks; Always Free resources are
  not charged. **Pick the home region carefully: it can't be changed later** and Always Free
  resources only live there. Choose the closest region that offers Ampere A1.
  VERIFY AGAINST OFFICIAL DOCS: Oracle Cloud Free Tier, Always Free Resources.
- **DuckDNS** (duckdns.org): sign in with GitHub or Google. Free.
- A **password manager** (Bitwarden, 1Password, KeePass) for the keys made below.

## 2. Create the server (Oracle console)
1. Compute → Instances → **Create instance**.
2. Image: **Canonical Ubuntu 24.04**. Shape: **VM.Standard.A1.Flex (Ampere, ARM)**,
   **1 OCPU, 6 GB memory**. That's within the Always Free allowance (reported in 2026 as
   2 OCPUs / 12 GB in total; VERIFY on your tenancy's Limits page).
3. Networking: keep "Assign a public IPv4 address" on.
4. SSH key: on your Windows PC run
   ```powershell
   ssh-keygen -t ed25519 -f $HOME\.ssh\oracle_hub
   ```
   and upload `oracle_hub.pub`. Keep `oracle_hub` (the private key) on your PC only.
5. Networking choices on the create page: *Create new virtual cloud network*, *Create new public
   subnet* (CIDR `10.0.0.0/24` is fine), private IPv4 *automatically assign*, **tick
   "Automatically assign public IPv4 address"**, IPv6 off. The new network already routes
   `0.0.0.0/0` to its Internet Gateway; don't add route rules.
6. Create. Note the **public IP** shown on the instance page.

**"Out of capacity for shape VM.Standard.A1.Flex"** is common on the free tier (no free Ampere
servers left in that availability domain). Try another availability domain under *Placement*, clear
any fault domain, or try again at quiet hours (early morning). Or use **VM.Standard.E2.1.Micro**
(also Always Free, 1 GB RAM: add 2 GB swap before building, see step 5). Upgrading the account to
Pay As You Go is said to help, but the account can then be charged: not without a budget alert.

Our images (`python:3.12-slim`, `caddy:2`) have ARM versions, so nothing changes for Ampere.

## 3. Open ports 80 and 443
Caddy needs both to get the HTTPS certificate. Two places:
1. **Oracle firewall:** instance → Subnet → Security List → *Add Ingress Rules*:
   source `0.0.0.0/0`, TCP, destination port `80`; and again for `443`.
2. **Ubuntu's own firewall** (Oracle's Ubuntu images ship rules that block everything except SSH;
   VERIFY on your image). After logging in (step 5):
   ```bash
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
   sudo netfilter-persistent save
   ```

## 4. DuckDNS name
1. On duckdns.org add a subdomain, e.g. `dukapos-hub` → `dukapos-hub.duckdns.org`.
2. Set its IP to the server's public IP and click *update ip*.
3. The DuckDNS **token** on that page is a secret: only needed if the IP ever changes. Keep it in the
   password manager.

## 5. Prepare the server
```powershell
ssh -i $HOME\.ssh\oracle_hub ubuntu@<SERVER_IP>
```
Then on the server:
```bash
sudo apt update && sudo apt -y upgrade
sudo apt install -y docker.io docker-compose-v2 git   # VERIFY package names on Ubuntu 24.04
sudo adduser --disabled-password --gecos "" deploy
sudo usermod -aG docker deploy
sudo mkdir -p /opt/duka-pos && sudo chown deploy:deploy /opt/duka-pos
sudo -iu deploy
```
Only on the 1 GB E2.1.Micro shape (as `ubuntu`), add swap so the Docker build has room:
```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

**Who runs what.** `deploy` has **no password**, on purpose, so it can't `sudo` (a `[sudo] password
for deploy` prompt just means "wrong user": press Ctrl+C).
- As **`deploy`** (`sudo -iu deploy`): `git pull`, `docker compose ...`, editing `hub/.env`.
- As **`ubuntu`** (type `exit` to get back): anything with `sudo` (packages, firewall, the Firebase key).
- Never `sudo git ...` in `/opt/duka-pos`: it leaves root-owned files and later pulls fail.

## 6. Let the server read the private repo (read-only deploy key)
As `deploy` on the server:
```bash
ssh-keygen -t ed25519 -f ~/.ssh/github_deploy -N ""
cat ~/.ssh/github_deploy.pub
printf 'Host github.com\n  IdentityFile ~/.ssh/github_deploy\n  IdentitiesOnly yes\n' >> ~/.ssh/config
```
On GitHub: repo → Settings → **Deploy keys** → *Add deploy key*, paste the `.pub` line,
**leave "Allow write access" off**. Then:
```bash
git clone git@github.com:roger254/Duka-POS.git /opt/duka-pos
cd /opt/duka-pos && git checkout main
```
(Compare the GitHub host fingerprint ssh shows on first connect with
docs.github.com → "GitHub's SSH key fingerprints".)

## 7. Settings (`hub/.env`) and first start
```bash
cd /opt/duka-pos/hub
cp .env.example .env && chmod 600 .env
nano .env
```
Fill in:
- `HUB_DOMAIN=dukapos-hub.duckdns.org`
- `HUB_PUBLIC_URL=https://dukapos-hub.duckdns.org`
- `HUB_DB_PATH=/data/hub.sqlite3`
- `HUB_ENCRYPTION_KEY=`: leave for now; it is made in the next step.

Build, make the encryption key, put it in `.env`, start:
```bash
docker compose build
docker compose run --rm hub python -m app.admin new-encryption-key
nano .env            # paste it after HUB_ENCRYPTION_KEY=
docker compose up -d
```
**Save the encryption key in your password manager too.** If it is lost, every shop's M-Pesa keys
must be entered again.

Check from your PC: open `https://dukapos-hub.duckdns.org/healthz` and you should see `{"status":"ok",...}`.
If not: `docker compose logs caddy` (certificate problems usually mean port 80/443 is still closed).

## 8. Create the shop
```bash
docker compose exec hub python -m app.admin create-shop "Your Shop Name"
```
It prints the shop **API key once**. Put it straight into the app (Shop settings → M-Pesa Hub, with
address `https://dukapos-hub.duckdns.org`) and your password manager.

M-Pesa (sandbox first): put the `DARAJA_*` values in `.env`, then
```bash
docker compose up -d
docker compose exec hub python -m app.admin set-daraja 1 --type paybill
```
then blank the `DARAJA_*` lines in `.env` and `docker compose up -d` again (the Hub keeps them
encrypted in its database).

## 9. Backups
```bash
chmod +x /opt/duka-pos/hub/deploy/backup.sh
/opt/duka-pos/hub/deploy/backup.sh        # try it once
crontab -e                                # add the line below
30 2 * * * /opt/duka-pos/hub/deploy/backup.sh >> $HOME/hub-backups/backup.log 2>&1
```
That keeps 14 nightly copies **on the server**. Once a week copy the newest one to your PC (and
keep it somewhere private: it holds shop data):
```powershell
scp -i $HOME\.ssh\oracle_hub ubuntu@<SERVER_IP>:/home/deploy/hub-backups/hub-*.sqlite3 .
```
(As `ubuntu`, you may need `sudo cp` the file to `/home/ubuntu` first.)

## 9b. Off-server backups (Backblaze B2, encrypted)
A copy that lives only on the server is lost with the server. `backup.sh` also sends each
nightly copy to Backblaze B2 and keeps 30 days there. The file is **encrypted on the server**
by rclone before it leaves, so Backblaze only ever sees scrambled data and file names.

Cost: the Hub database is a few MB, so 30 copies stay well inside B2's free 10 GB.
`VERIFY AGAINST OFFICIAL DOCS: Backblaze B2 pricing` (free allowance, and whether a card is needed).

**1. Backblaze (in the browser)**
- Create a Backblaze account. Then **Buckets → Create a Bucket**:
  - Name: something unique such as `dukapos-hub-backups-<random letters>`.
  - Files: **Private**.
- Open the bucket's **Lifecycle Settings** and choose **Keep only the last version of the file**.
- **Application Keys → Add a New Application Key**:
  - Access: **only this bucket**.
  - Type: **Read and Write**.
- Copy the `keyID` and `applicationKey`. The key is shown once. Put both straight into your
  password manager. Never put them in chat, email or git.

**2. rclone on the server**

Install it as `ubuntu`:
```bash
sudo apt-get install -y rclone
```
Then set it up as `deploy` with `sudo -iu deploy` and `rclone config`. Type the keys at its prompts, not on the command line, so they never land in the shell history.
- **n** (new remote), name `b2`, storage `b2`:
  - `account` = the keyID.
  - `key` = the applicationKey.
  - `hard_delete` = `true`.
  - Everything else: press Enter for the default.
- **n** (new remote), name `dukapos-offsite`, storage `crypt`:
  - `remote` = `b2:<your bucket name>/hub`.
  - Filename encryption: `standard`. Directory name encryption: `true`.
  - `password`: choose **g** (generate) and save it in your password manager.
  - `password2` (salt): also **g**, and save it too.
- **q** to quit, then run `chmod 600 ~/.config/rclone/rclone.conf`.

**Without the two crypt passwords the backups can't be read, by anyone, including you.** Keep
them (and the B2 keyID and applicationKey) in your password manager, not only on the server.

`VERIFY AGAINST OFFICIAL DOCS: rclone crypt and b2 backends` (prompt wording and the `--b2-hard-delete` flag).

**3. Check it**
```bash
/opt/duka-pos/hub/deploy/backup.sh      # ends with "off-server ok"
rclone ls dukapos-offsite:              # readable names (decrypted for you)
rclone ls b2:<your bucket name>         # scrambled names: what Backblaze stores
```
If the log says `WARNING: no off-server copy`, the remote isn't named `dukapos-offsite` or
rclone isn't installed for the `deploy` user.

**4. Restore** (new or broken server)

Install rclone and run `rclone config` again with the same names, the same B2 keys and the **same
two passwords**. Then, as `deploy`:
```bash
rclone ls dukapos-offsite:                                   # pick the newest
rclone copy dukapos-offsite:hub-YYYYMMDD-HHMMSS.sqlite3 /tmp/
cd /opt/duka-pos/hub
docker compose stop hub
docker compose cp /tmp/hub-YYYYMMDD-HHMMSS.sqlite3 hub:/data/hub.sqlite3
docker compose start hub
rm /tmp/hub-YYYYMMDD-HHMMSS.sqlite3
```
The Hub also needs the **same `hub/.env`**. The M-Pesa credentials in the database are encrypted
with its key, so keep a copy of `.env` in your password manager as well.

## 10. Push notifications (Firebase)
Needed for the "Shift request" notification on the owner's Android phone. The key is a secret:
copy it with `scp`, never paste it anywhere.

On your PC:
```powershell
scp -i $HOME\.ssh\oracle_hub "C:\path\to\your-firebase-key.json" ubuntu@<SERVER_IP>:/tmp/firebase-service-account.json
```
On the server as **`ubuntu`**. The Hub runs inside Docker as user id **10001**, so that user must
own the key (otherwise the log says `push disabled ... (PermissionError)`):
```bash
sudo mkdir -p /opt/duka-pos/hub/secrets
sudo mv /tmp/firebase-service-account.json /opt/duka-pos/hub/secrets/
sudo chown -R 10001:10001 /opt/duka-pos/hub/secrets
sudo chmod 700 /opt/duka-pos/hub/secrets
sudo chmod 400 /opt/duka-pos/hub/secrets/firebase-service-account.json
```
Then as **`deploy`**, add to `hub/.env`:
```
FCM_PROJECT_ID=<FCM_PROJECT_ID>
FCM_SERVICE_ACCOUNT_FILE=/run/secrets/firebase-service-account.json
```
and restart and check:
```bash
cd /opt/duka-pos/hub && docker compose up -d --force-recreate hub
docker compose logs hub | grep -i push
```
Want: `push: Firebase Cloud Messaging on for project ...`. `push: off` means the two `.env` lines are
missing; `push disabled: ...` names the problem (e.g. `PermissionError`, `FileNotFoundError`).
Replacing the key later: same steps, as `ubuntu` (only user 10001 can read the folder).

### 10b. Admin dashboard login

The dashboard is at `https://<HUB_DOMAIN>/admin`. Create your login once, as `deploy`:
```bash
cd /opt/duka-pos/hub
docker compose exec -it hub python -m app.admin create-admin you@example.com
```
It asks for a password twice (12+ characters; it is never shown or stored in plain text), then
prints an authenticator setup key. Add it in Google Authenticator / Microsoft Authenticator /
2FAS ("enter a setup key", time-based) and keep the key in your password manager: logging in
needs the email, the password and the app's 6-digit code. Five wrong tries lock that email for
15 minutes. Sessions end after 30 minutes idle or 8 hours.

## 11. One-click updates from GitHub (optional, later)
The `deploy-hub` workflow (Actions tab → *Run workflow*) updates the server for you. Make a
separate key for GitHub Actions on your PC:
```powershell
ssh-keygen -t ed25519 -f $HOME\.ssh\hub_actions -N '""'
```
Add `hub_actions.pub` to `/home/deploy/.ssh/authorized_keys` on the server, then set these
**GitHub secrets** (repo → Settings → Secrets and variables → Actions):

| Secret | Value |
|---|---|
| `HUB_SSH_KEY` | contents of `hub_actions` (private key) |
| `HUB_SSH_KNOWN_HOSTS` | output of `ssh-keyscan -t ed25519 <SERVER_IP>`: first check it matches `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` run on the server |
| `HUB_SSH_HOST` | the server IP |
| `HUB_SSH_USER` | `deploy` |
| `HUB_DEPLOY_PATH` | `/opt/duka-pos` |
| `HUB_URL` | `https://dukapos-hub.duckdns.org` |

## 12. Things to know
- **Idle reclaim:** Oracle may reclaim Always Free instances that sit idle for a long time
  (VERIFY AGAINST OFFICIAL DOCS: Always Free Resources, "Idle Always Free compute instances"). Keep
  the off-server backups; with them a new server is an hour's work.
- **Public IP:** it stays while the instance exists. If you recreate the server, update DuckDNS.
- **Data protection:** before real customers' data (names, M-Pesa phone numbers) goes on this
  server, check registration with the ODPC and the rules on keeping data outside Kenya.
  VERIFY AGAINST OFFICIAL DOCS: Data Protection Act 2019, ODPC registration regulations.
- **Updates:** `sudo apt update && sudo apt -y upgrade` monthly (as `ubuntu`). New Hub code, as
  `deploy`: `cd /opt/duka-pos && git pull && cd hub && docker compose up -d --build` (or use step
  11). The Hub upgrades its database by itself on start.
