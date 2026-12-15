#!/bin/sh
# Import an RDB snapshot into the Redis sidecar (BullMQ queues) and verify.
# The pod must be scaled to 0 while copying, then scaled back to 1 so redis
# loads /data/dump.rdb on startup.
# Usage: ./import-k8s-redis.sh <dump.rdb> [namespace]
set -eu

RDB="$1"
NS="${2:-checkokay}"
POD=$(kubectl -n "$NS" get pod -l app=checkokay -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

echo "Scaling checkokay down (sidecars stop too)..."
kubectl -n "$NS" scale deploy/checkokay --replicas=0
kubectl -n "$NS" wait --for=delete pod -l app=checkokay --timeout=120s

# Start only to get a pod we can copy into, then copy the RDB into the PVC path.
# Simpler alternative: use a helper pod mounting the redis-data PVC.
kubectl -n "$NS" run rdb-restore --rm -i --restart=Never \
  --image=redis:6.2-alpine \
  --overrides="{\"spec\":{\"volumes\":[{\"name\":\"redis-data\",\"persistentVolumeClaim\":{\"claimName\":\"redis-data\"}}],\"containers\":[{\"name\":\"rdb-restore\",\"image\":\"redis:6.2-alpine\",\"command\":[\"sleep\",\"300\"],\"volumeMounts\":[{\"name\":\"redis-data\",\"mountPath\":\"/data\"}]}]}}" \
  -- sh -c "cat > /data/dump.rdb"
# NOTE: with --rm -i you stream the file on stdin; for large files prefer:
#   kubectl -n "$NS" cp "$RDB" rdb-restore:/data/dump.rdb

echo "Restarting checkokay so redis loads the RDB..."
kubectl -n "$NS" scale deploy/checkokay --replicas=1
kubectl -n "$NS" wait --for=condition=ready pod -l app=checkokay --timeout=300s

POD=$(kubectl -n "$NS" get pod -l app=checkokay -o jsonpath='{.items[0].metadata.name}')
COUNT=$(kubectl -n "$NS" exec "$POD" -c redis -- sh -c \
  "redis-cli -a \"\$REDIS_PASSWORD\" --scan --pattern 'bull:*' | wc -l")
echo "BullMQ keys in k8s redis: $COUNT"
