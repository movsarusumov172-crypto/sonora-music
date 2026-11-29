#!/bin/sh
set -eu
if [ "$#" -ne 1 ]; then
    echo "Usage: $0 BACKUP_DIRECTORY" >&2
    exit 2
fi
mkdir -p "$1"
umask 077
backup_path="$1/music-$(date -u +%Y%m%dT%H%M%SZ).sql.gz"
temp_path="$backup_path.tmp.sql"
trap 'rm -f "$temp_path"' EXIT HUP INT TERM
docker compose exec -T db sh -c 'exec pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > "$temp_path"
gzip -c "$temp_path" > "$backup_path.tmp"
mv "$backup_path.tmp" "$backup_path"
printf 'Database backup: %s\n' "$backup_path"
