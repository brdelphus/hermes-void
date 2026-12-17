# Docker Compose operations

## Project layout

```
/srv/<stack>/
  compose.yaml          # or docker-compose.yml
  .env                  # secrets, gitignored, mode 600
  app/
    Dockerfile
```

- `docker compose config` renders the final merged config (env substitution) —
  use it before every deploy to catch missing variables.
- `-f` selects a non-default compose file; `-p <project>` sets project name.
  The project name prefixes containers, networks and volumes — changing it
  creates NEW volumes (fresh first run). A compose file in `/tmp` becomes project
  `tmp`; harmless, but name it explicitly.
- Build context: `build.context` can be the repo root while the Dockerfile lives
  in a subdir — then `-f` is mandatory and every build command needs it.

## Gates for a self-hosted app

1. Architecture of the image first (multi-arch check; ARM hosts).
2. Package/dependency from distro repo or official image, pinned tag
   (`image: app:1.2.3`), never `latest`.
3. Reverse proxy with TLS; app port not public.
4. Persistence: named volumes for DB data and uploads; bind mounts only when the
   host path matters, with explicit UID/GID.
5. Healthchecks on the app and DB (`pg_isready`, HTTP endpoint) and
   `depends_on: {db: {condition: service_healthy}}`.
6. Resource floor: app + DB needs ~1 CPU / 1-2 GB; small VMs choke.
7. Backup job scheduled on day one (DB dump + volume copy).
8. Log rotation via daemon.json or `logging` per service.

## Common pitfalls

- **`down -v` deletes named volumes** (data). Use plain `down` to keep data; use
  `down -v` only for a deliberate clean reset. Re-running first-run logic (admin
  user/domain creation) often needs `down -v`.
- **`restart: always` at boot** brings containers back without compose; if the
  stack is supervised by a runit service, choose one.
- **`depends_on` without health condition** only orders start, not readiness —
  apps crash on DB not ready and enter restart loops.
- **Profiles**: optional services (`profiles: [macros]`) stay stopped unless
  the profile is enabled — a service `Exited (0)` with a `profiles` key in the
  compose is intentional, not a failure.
- **Ports**: `"8080:80"` binds all interfaces; use `"127.0.0.1:8080:80"` to keep
  it local behind the proxy. UDP needs `/udp` suffix.
- **Volume permissions**: container runs as a UID (often 999/1000) that must own
  the host dir/tree; `chown -R <uid>:<gid>`. Rootless containers with non-root
  images fail on bind mounts with EACCES.
- **`.env` interpolation**: values with `$` must be escaped (`$$`); comments and
  blank lines are fine. Values are read at parse time — `docker compose config`
  catches surprises.
- **Compose `up` recreates containers** whose config changed; data in named
  volumes survives, data in container layer does not.
- **orphan containers** after renaming a service stay around: `--remove-orphans`.
- **Build cache after source change**: a `COPY . .` early invalidates all
  following layers; copy dependency manifests first (lockfile) then source.
  Rebuilds after a source edit should be quick if layers are ordered.
- Long builds: run detached with log (`docker compose build > build.log 2>&1 &`
  via the tool's background mode), not in a short timeout.
- `--wait` on `up` waits for health; if a service has no healthcheck it only
  waits for running.

## Update and rollback

- Pin the new tag in compose, `docker compose pull <svc>`, then
  `docker compose up -d <svc>`.
- Rollback = revert the tag and `up -d`; the old image must still be local or
  still on the registry (don't prune before the new version is validated).
- Prefer re-tagging with `docker buildx imagetools create` over rebuilding to
  point `latest` to an already-built digest.
- After a DB major image bump, backup + migration step first; don't rely on
  downgrade of the data directory.

## Verify

```sh
docker compose ps
docker compose logs --tail 50 <svc>
curl -fsS http://127.0.0.1:<port>/<health>    # or exec into the container
```
