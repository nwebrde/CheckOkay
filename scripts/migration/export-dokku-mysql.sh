#!/bin/sh
# Export the Dokku MySQL database to a local SQL dump.
# Usage: ./export-dokku-mysql.sh [dokku-mysql-service] [output.sql]
set -eu

SERVICE="${1:-checkokay-db}"
OUT="${2:-/tmp/checkokay-mysql-$(date +%F-%H%M%S).sql}"

echo "Exporting dokku mysql service '$SERVICE' -> $OUT"
dokku mysql:export "$SERVICE" > "$OUT"

echo "Done. Size: $(du -h "$OUT" | cut -f1)"
echo "Sanity check (tables in dump): $(grep -c 'CREATE TABLE' "$OUT")"
