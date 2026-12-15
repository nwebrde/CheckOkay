#!/bin/sh
# Import a SQL dump into the MySQL sidecar of the checkokay pod.
# Usage: ./import-k8s-mysql.sh <dump.sql> [namespace]
set -eu

DUMP="$1"
NS="${2:-checkokay}"
POD=$(kubectl -n "$NS" get pod -l app=checkokay -o jsonpath='{.items[0].metadata.name}')
DB=$(kubectl -n "$NS" get cm checkokay-config -o jsonpath='{.data.DATABASE}')

echo "Importing $DUMP into mysql sidecar of pod $POD (db: $DB)"

# Recreate the schema empty so the import is clean
kubectl -n "$NS" exec "$POD" -c mysql -- sh -c \
  "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e 'DROP DATABASE IF EXISTS $DB; CREATE DATABASE $DB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;'"

kubectl -n "$NS" cp "$DUMP" "$POD:/tmp/import.sql" -c mysql
kubectl -n "$NS" exec "$POD" -c mysql -- sh -c \
  "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" $DB < /tmp/import.sql"
kubectl -n "$NS" exec "$POD" -c mysql -- rm /tmp/import.sql

echo "Import finished."
