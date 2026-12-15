#!/bin/sh
# Export the Dokku Redis (BullMQ queues) as an RDB snapshot.
# Usage: ./export-dokku-redis.sh [dokku-redis-service] [output.rdb]
set -eu

SERVICE="${1:-checkokay-redis}"
OUT="${2:-/tmp/checkokay-queues-$(date +%F-%H%M%S).rdb}"

# Resolve the redis connection URL from the dokku plugin
REDIS_URL=$(dokku redis:info "$SERVICE" | grep -iE 'url|dsn' | head -1 | sed -E 's/^[^:]*: *//')
if [ -z "$REDIS_URL" ]; then
  echo "Could not resolve redis URL from 'dokku redis:info $SERVICE'." >&2
  echo "Pass it explicitly: REDIS_URL=redis://:pass@host:port ./export-dokku-redis.sh" >&2
  exit 1
fi

echo "Forcing SAVE on dokku redis '$SERVICE'"
redis-cli -u "$REDIS_URL" SAVE

echo "Downloading RDB snapshot -> $OUT"
redis-cli -u "$REDIS_URL" --rdb "$OUT"

echo "Done. Size: $(du -h "$OUT" | cut -f1)"
echo "BullMQ keys on source: $(redis-cli -u "$REDIS_URL" --scan --pattern 'bull:*' | wc -l)"
