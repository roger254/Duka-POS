#!/usr/bin/env bash
# Nightly copy of the Hub database, kept on the server for 14 days, plus an encrypted
# copy in Backblaze B2 for 30 days once that is set up (docs/Hosting_Oracle.md, step 9b).
# Install (on the server, as the deploy user):  crontab -e  and add
#   30 2 * * * /opt/duka-pos/hub/deploy/backup.sh >> $HOME/hub-backups/backup.log 2>&1
set -euo pipefail

HUB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-$HOME/hub-backups}"
KEEP_DAYS="${KEEP_DAYS:-14}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
cd "$HUB_DIR"

# SQLite's online backup: a consistent copy even while the Hub is writing.
docker compose exec -T hub python -c "
import sqlite3
src = sqlite3.connect('/data/hub.sqlite3')
dst = sqlite3.connect('/data/backup.sqlite3')
src.backup(dst)
dst.close(); src.close()
"
docker compose cp hub:/data/backup.sqlite3 "$BACKUP_DIR/hub-$STAMP.sqlite3"
docker compose exec -T hub rm -f /data/backup.sqlite3
chmod 600 "$BACKUP_DIR/hub-$STAMP.sqlite3"

find "$BACKUP_DIR" -name 'hub-*.sqlite3' -mtime "+$KEEP_DAYS" -delete
echo "$(date -u +%FT%TZ) backup ok: hub-$STAMP.sqlite3"

# Off-server copy (docs/Hosting_Oracle.md, step 9b): rclone's encrypted remote over a
# Backblaze B2 bucket. The file is encrypted on this server before it leaves; the keys and
# passwords live only in ~/.config/rclone/rclone.conf. Skipped until that remote exists.
OFFSITE_REMOTE="${OFFSITE_REMOTE:-dukapos-offsite}"
OFFSITE_KEEP_DAYS="${OFFSITE_KEEP_DAYS:-30}"
if command -v rclone >/dev/null && rclone listremotes | grep -qx "$OFFSITE_REMOTE:"; then
  rclone copy "$BACKUP_DIR/hub-$STAMP.sqlite3" "$OFFSITE_REMOTE:"
  rclone delete --min-age "${OFFSITE_KEEP_DAYS}d" --b2-hard-delete "$OFFSITE_REMOTE:"
  echo "$(date -u +%FT%TZ) off-server ok: hub-$STAMP.sqlite3 (keeping ${OFFSITE_KEEP_DAYS} days)"
else
  echo "$(date -u +%FT%TZ) WARNING: no off-server copy (rclone remote '$OFFSITE_REMOTE' not set up)"
fi
