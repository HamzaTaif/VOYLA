# Viola Cafe PostgreSQL Backup & Restore Guide

All sales, shifts, inventory movements, recipes, supplier ledgers, double-entry journals, audit logs, and KPRA invoice references live in PostgreSQL.

## 1. Create a Compressed Backup (`pg_dump`)

```bash
export PGPASSWORD="your_pg_password"
mkdir -p backups
pg_dump -h 127.0.0.1 -p 5432 -U viola -Fc -f "backups/viola_cafe_$(date +%Y%m%d_%H%M%S).dump" viola_cafe
```

Using Docker Compose:
```bash
docker compose exec -T postgres pg_dump -U viola -Fc viola_cafe > "backups/viola_cafe_$(date +%Y%m%d_%H%M%S).dump"
```

## 2. Automated Daily Nightly Backup (Recommended)

Add a cron job (Linux) or Windows Task Scheduler task at **03:00 AM PKT** every night:
```cron
0 3 * * * PGPASSWORD='your_pg_password' pg_dump -h 127.0.0.1 -U viola -Fc viola_cafe > /var/backups/viola_cafe/viola_cafe_$(date +\%Y\%m\%d).dump && find /var/backups/viola_cafe -mtime +30 -delete
```
Sync `/var/backups/viola_cafe` off-site daily (e.g., `rclone copy` to Google Drive / Backblaze B2 / S3) so a damaged counter PC never causes data loss.

## 3. Restore From Backup (`pg_restore`)

1. Stop the Viola Cafe backend so no writes occur during restore.
2. Restore into a fresh database (or overwrite existing with `--clean --if-exists`):
```bash
export PGPASSWORD="your_pg_password"
createdb -h 127.0.0.1 -U viola viola_cafe_restored
pg_restore -h 127.0.0.1 -U viola -d viola_cafe_restored --no-owner backups/viola_cafe_20261207_030000.dump
```
3. Run `dart run bin/migrate.dart` to verify schema version consistency.
4. Start the Viola Cafe backend and verify Trial Balance (`GET /api/accounting/trial-balance`) and latest KPRA invoice status.
