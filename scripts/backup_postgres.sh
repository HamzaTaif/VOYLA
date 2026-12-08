#!/usr/bin/env bash
# Nightly compressed PostgreSQL backup for Viola Cafe Management System.
# Usage: ./scripts/backup_postgres.sh [backup_dir]
set -euo pipefail

BACKUP_DIR="${1:-/var/backups/viola_cafe}"
PG_HOST="${PG_HOST:-127.0.0.1}"
PG_PORT="${PG_PORT:-5432}"
PG_DATABASE="${PG_DATABASE:-viola_cafe}"
PG_USER="${PG_USER:-viola}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"

mkdir -p "$BACKUP_DIR"
STAMP="$(TZ=Asia/Karachi date +%Y%m%d_%H%M%S)"
OUT_FILE="$BACKUP_DIR/viola_cafe_${STAMP}.dump"

if [[ "${USE_DOCKER:-false}" == "true" ]]; then
  docker compose exec -T postgres pg_dump -U "$PG_USER" -Fc "$PG_DATABASE" > "$OUT_FILE"
else
  pg_dump -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -Fc -f "$OUT_FILE" "$PG_DATABASE"
fi

# Verify archive integrity via pg_restore --list
pg_restore --list "$OUT_FILE" >/dev/null

# Prune old local backups
find "$BACKUP_DIR" -type f -name 'viola_cafe_*.dump' -mtime +"$RETENTION_DAYS" -delete

echo "Backup verified: $OUT_FILE ($(du -h "$OUT_FILE" | cut -f1))"
