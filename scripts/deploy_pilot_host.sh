#!/usr/bin/env bash
# Provisions Viola Cafe backend + PostgreSQL 16 + automatic Caddy HTTPS + nightly backups
# on the agreed pilot host (Ubuntu 22.04/24.04 VPS with Docker Compose).
#
# Usage:
#   DOMAIN=pos.yourcafe.pk ./scripts/deploy_pilot_host.sh
set -euo pipefail

DOMAIN="${DOMAIN:?Set DOMAIN=pos.yourcafe.pk before running}"

if [[ ! -f .env ]]; then
  cp .env.example .env
  JWT_RAND="$(openssl rand -hex 32)"
  PG_RAND="$(openssl rand -hex 16)"
  sed -i "s|^JWT_SECRET=.*|JWT_SECRET=${JWT_RAND}|" .env
  sed -i "s|^PG_PASSWORD=.*|PG_PASSWORD=${PG_RAND}|" .env
  sed -i "s|^PUBLIC_BASE_URL=.*|PUBLIC_BASE_URL=https://${DOMAIN}|" .env
  echo "Generated .env with random JWT_SECRET and PG_PASSWORD."
fi

cat <<EOF > Caddyfile
${DOMAIN} {
    encode gzip
    reverse_proxy backend:8080
}
EOF

echo "==> Starting PostgreSQL, Viola Cafe backend, and Caddy HTTPS..."
docker compose --profile https up -d --build

echo "==> Waiting for HTTPS health check on https://${DOMAIN}/health ..."
for i in $(seq 1 15); do
  if curl -sf "https://${DOMAIN}/health"; then
    echo ""
    echo "Viola Cafe HTTPS backend is LIVE at https://${DOMAIN}"
    break
  fi
  sleep 2
done

echo "==> Installing daily 03:00 AM PKT (22:00 UTC) PostgreSQL backup cron..."
CRON_CMD="0 22 * * * cd $(pwd) && USE_DOCKER=true ./scripts/backup_postgres.sh /var/backups/viola_cafe >> /var/log/viola_cafe_backup.log 2>&1"
(crontab -l 2>/dev/null | grep -v "backup_postgres.sh"; echo "$CRON_CMD") | crontab -
echo "Done. Backups scheduled daily at 03:00 AM PKT."
