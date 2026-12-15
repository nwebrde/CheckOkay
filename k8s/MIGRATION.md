# Migration plan: Dokku → Rancher Kubernetes

> **Status: EXECUTED 2026-12-15.** Dokku services were `checkokay-db` (mysql:8.2.0) and
> `checkokay-redis` (redis:7.2.4). MySQL: 11 tables imported, row counts verified.
> Redis: RDB snapshot loaded, 152 `bull:*` keys present, delayed jobs intact
> (checkQueue: 2, queue: 1). Redis sidecar uses 7.2-alpine (RDB compat) and no AOF
> (redis 7 ignores dump.rdb at boot when AOF is enabled). Deployment is via Fleet
> GitRepo `checkokay` (fleet/gitrepo.yaml); secret `checkokay-secret` created out-of-band.

Scope: move the CheckOkay app, its MySQL database and the BullMQ queues (Redis)
from the Dokku host to a single-pod Kubernetes deployment (app + MySQL sidecar +
Redis sidecar, see `k8s/deployment.yaml`).

## 0. Prerequisites / compatibility checks

Dokku apps in scope:

- `checkokay` — main app (Next.js + API + BullMQ workers). Replaced by the pod in
  `k8s/deployment.yaml` (app + MySQL sidecar + Redis sidecar + bullmq-viewer).
- `checkokay-website` — stateless marketing site from the separate repo
  `github.com/nwebrde/CheckOkay-website` (`/Users/I766487/devPrivat/CheckOkay-website`).
  **No data to migrate** (no DB, no queues). Replaced by the scalable, sidecar-free
  Deployment in `k8s/website/` on host `checkokay.com`.
- `checkokay-bullmq-viewer` — BullMQ UI, becomes a container in the main app pod
  (`queues.checkokay.com`). Uses the fork's image `ghcr.io/nwebrde/bull-monitor:latest`
  from the separate repo `github.com/nwebrde/bull-monitor`
  (`/Users/I766487/devPrivat/bull-monitor`). No data to migrate — it only reads Redis.

- [ ] Discover the linked plugin services and their versions:
  ```sh
  dokku mysql:list        # e.g. checkokay-db
  dokku redis:list        # e.g. checkokay-redis
  dokku mysql:info <mysql-service>
  dokku redis:info <redis-service>
  ```
  The scripts in `scripts/migration/` take the service names as arguments
  (defaults: `checkokay-db`, `checkokay-redis`).
- [ ] MySQL major version on Dokku must match the sidecar image `mysql:8.2`.
      If Dokku runs 5.7, upgrade Dokku's MySQL first or change the sidecar image
      to the matching version.
- [ ] Confirm the app image contains `packages/db/dist/migrate.js` (it does — the
      image CMD runs it before starting Next.js).
- [ ] Reserve a maintenance window. The cutover requires a short downtime because
      both old (Dokku) and new (K8s) app instances must never run BullMQ workers
      against their own Redis at the same time, and MySQL must be single-writer.
- [ ] `kubectl` access to the Rancher cluster, namespace `checkokay` creatable.
- [ ] Ingress (nginx class) + cert-manager available, DNS for `app.checkokay.com`
      controlled by you.

## 1. Deploy the empty K8s stack (no cutover yet)

Deployment is GitOps via Fleet: `fleet/gitrepo.yaml` (GitRepo `checkokay` in
`fleet-local`) makes Fleet deploy everything under `k8s/` from this repo.

Bootstrap once, then let Fleet do the rest:
```sh
git push origin main                       # Fleet only sees committed files
kubectl apply -f fleet/gitrepo.yaml         # one-time bootstrap
# create the secret out-of-band (template: fleet/secret.example.yaml — it is NOT
# under k8s/, so Fleet never applies it):
kubectl create secret generic checkokay-secret -n checkokay --from-literal=...
kubectl -n fleet-local get gitrepo checkokay   # watch Ready condition
```

Verify the pod starts and the app becomes ready *against empty databases*
(migrations will run on first boot and create the schema):

```sh
kubectl -n checkokay get pods
kubectl -n checkokay logs deploy/checkokay -c app
```

Then scale the app down again so nothing writes during the data copy:

```sh
kubectl -n checkokay scale deploy/checkokay --replicas=0
kubectl -n checkokay wait --for=delete pod -l app=checkokay --timeout=120s
```

## 2. Migrate MySQL

1. Stop both Dokku apps to freeze writes and workers:
   ```sh
   dokku ps:stop checkokay
   dokku ps:stop checkokay-website
   dokku ps:stop checkokay-bullmq-viewer
   ```
2. Export the Dokku database (see `scripts/migration/export-dokku-mysql.sh`):
   ```sh
   ./scripts/migration/export-dokku-mysql.sh <mysql-service> /tmp/checkokay-$(date +%F).sql
   # or directly: dokku mysql:export <mysql-service> > /tmp/checkokay-$(date +%F).sql
   ```
   (Fallback: `dokku mysql:connect <mysql-service>` then `mysqldump ...`.)
3. Wipe the freshly-created empty schema in the K8s sidecar so the import is clean:
   ```sh
   kubectl -n checkokay scale deploy/checkokay --replicas=1   # sidecars come up with the pod
   kubectl -n checkokay exec deploy/checkokay -c mysql -- \
     mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "DROP DATABASE initio; CREATE DATABASE initio CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
   ```
4. Import the dump (see `scripts/migration/import-k8s-mysql.sh`):
   ```sh
   kubectl cp /tmp/checkokay-*.sql checkokay/<pod-name>:/tmp/dump.sql -c mysql
   kubectl -n checkokay exec deploy/checkokay -c mysql -- \
     mysql -uroot -p"$MYSQL_ROOT_PASSWORD" initio < /tmp/dump.sql   # via sh -c pipe
   ```
5. Verify row counts per table match the Dokku source:
   ```sh
   # on dokku:  dokku mysql:connect <mysql-service> -c "SELECT COUNT(*) FROM bwell_user;" etc.
   # in k8s:    kubectl -n checkokay exec deploy/checkokay -c mysql -- mysql ... -e "..."
   ```

## 3. Migrate the BullMQ queues (Redis)

BullMQ stores everything (waiting, delayed, repeatable, streams) as plain Redis
keys under `bull:*`. A full RDB snapshot therefore migrates the queues exactly,
including delayed jobs — no job is lost or duplicated.

1. With the Dokku apps already stopped (step 2.1), force a snapshot on the Dokku Redis:
   ```sh
   dokku redis:connect <redis-service>   # then: SAVE
   ```
2. Download the RDB (see `scripts/migration/export-dokku-redis.sh`):
   ```sh
   ./scripts/migration/export-dokku-redis.sh <redis-service> /tmp/checkokay-queues.rdb
   # or manually: redis-cli -u "$(dokku redis:info <redis-service>)" --rdb /tmp/checkokay-queues.rdb
   ```
3. Record queue sizes on the source for later verification:
   ```sh
   redis-cli -u "$DOKKU_REDIS_URL" --scan --pattern 'bull:*' | wc -l
   ```
4. Place the RDB into the K8s Redis sidecar **before Redis starts** (or restart it after):
   ```sh
   kubectl -n checkokay scale deploy/checkokay --replicas=0
   # copy into the PVC via a temporary helper pod, or:
   kubectl -n checkokay cp /tmp/checkokay-queues.rdb <pod>:/data/dump.rdb -c redis
   kubectl -n checkokay scale deploy/checkokay --replicas=1
   ```
   Redis loads `/data/dump.rdb` automatically on startup (dir is `/data` because of the
   PVC mount; AOF is also enabled, so take the RDB from a `SAVE` for consistency).
5. Verify the queues arrived (see `scripts/migration/import-k8s-redis.sh`):
   ```sh
   kubectl -n checkokay exec deploy/checkokay -c redis -- \
     redis-cli -a "$REDIS_PASSWORD" --scan --pattern 'bull:*' | wc -l
   ```
   Compare with the count from step 3. Optionally open bull-board against the new
   Redis to eyeball `checkQueue`, `emailQueue`, `pushQueue`, `queue`.

## 4. Cutover

0. Website (no downtime needed, do this first or in parallel — it is part of the
   same Fleet GitRepo path `k8s/website/`):
   ```sh
   kubectl -n checkokay-website rollout status deploy/checkokay-website
   # then point DNS for checkokay.com / www.checkokay.com at the Rancher ingress
   # and afterwards: dokku ps:stop checkokay-website
   ```
1. Start the K8s app (replicas=1). The image CMD runs `migrate.js` first, applying
   any schema drift since the dump, then starts Next.js + BullMQ workers.
   ```sh
   kubectl -n checkokay scale deploy/checkokay --replicas=1
   kubectl -n checkokay rollout status deploy/checkokay
   ```
2. Smoke tests: login, create a check-in, confirm a reminder job appears in
   `bull:checkQueue:*`, send a test mail/push, open `https://queues.checkokay.com`
   (the in-pod BullMQ viewer replacing `checkokay-bullmq-viewer`).
3. Point DNS / Cloudflare for `app.checkokay.com` and `queues.checkokay.com` at the
   Rancher ingress (or keep the Cloudflare tunnel and re-target it). `checkokay.com`
   was already cut over in step 4.0.
4. Monitor for 24h: `kubectl -n checkokay logs deploy/checkokay -c app --tail=200`,
   queue depths, MySQL replication n/a (sidecar), PVC disk usage.

## 5. Rollback

If anything fails before DNS cutover: `dokku ps:start checkokay`,
`dokku ps:start checkokay-website` and `dokku ps:start checkokay-bullmq-viewer` —
the Dokku apps, MySQL and Redis were never modified (only read), so rollback is
instant.

## 6. Decommission (after 1 week stable)

```sh
dokku apps:destroy checkokay --force
dokku apps:destroy checkokay-website --force
dokku apps:destroy checkokay-bullmq-viewer --force
dokku mysql:destroy <mysql-service> --force
dokku redis:destroy <redis-service> --force
```
Keep the exported `.sql` and `.rdb` files as backup until then.
