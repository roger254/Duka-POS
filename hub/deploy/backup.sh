#!/usr/bin/env bash
# Nightly copy of the Hub database, kept on the server for 14 days.
# Install (on the server, as the deploy user):  crontab -e  and add
#   30 2 * * * /opt/duka-pos/hub/deploy/backup.sh >> $HOME/hub-backups/backup.log 2>&1
# Copy a recent file OFF the server now and then (see docs/Hosting_Oracle.md, step 9):
# a backup that only lives on the same server is lost with it.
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
