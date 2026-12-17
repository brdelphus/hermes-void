---
name: docker-ops
description: "Use when operating Docker: daemon, compose, images."
version: 1.0.0
author: Valéria
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [docker, compose, containers, buildx, registries, ghcr, runit, ops]
triggers:
  - "docker"
  - "docker compose"
  - "dockerd"
  - "docker buildx"
  - "docker image"
  - "container"
  - "docker daemon"
---

# Docker Operations (umbrella)

## When to Use

Use for anything Docker on a host: installing/configuring the daemon (runit,
systemd, OpenRC), running and supervising Compose stacks, building images
(including multi-arch buildx), inspecting and pushing to registries (Docker Hub,
GHCR, private), debugging containers (permissions, disk, OOM, network, logs) and
reviewing container security. Also load it when Docker is one layer of a bigger
task (self-hosted app, Void host maintenance, cluster node image build).

Do NOT install Docker on a host that is already a Kubernetes node — pick one
container runtime per host. Use Docker for VM workloads; k3s for cluster
workloads (`k3s-ops`).

## Ground rules

- **Package from the distro repo**, not `curl | sh`. On Void: `xbps-query -Rs
  docker` shows `docker`, `docker-cli`, `docker-compose`, `docker-buildx`. Check
  the handbook/package query before assuming anything.
- **Docker CLI needs the socket (`/var/run/docker.sock`).** The user must be in
  group `docker`; the current shell keeps the old group set — use
  `sg docker -c "docker ..."` to apply immediately without re-login.
- **`chpst -u` / `su` drop supplementary groups** → `docker` group is lost and
  the CLI fails with permission denied. Services that drive Docker run as root
  (the daemon is root anyway), or use a dedicated user with explicit
  `supplementary_groups` and test with `sg`.
- **Pin image tags** (never `latest` in a committed file); updates are a decision,
  not a surprise. Pin digests for critical images.
- **App never exposed directly**: reverse proxy with TLS in front; app ports
  bound to `127.0.0.1` or internal compose networks; firewall closed except
  80/443.
- **Backups are part of the install**: DB dump + named volumes on a schedule,
  and a tested restore.
- **No secrets in versioned files**: `.env` gitignored (mode 600) or an external
  secret store; never `ENV` in Dockerfile, never in compose committed.
- **Prove, don't assume**: `docker ps` Running is not health; hit the real
  endpoint from the host/inside the container. Logs: `docker logs --tail 100`,
  `docker compose logs <svc>`.
- **Multi-arch before deploy**: check the manifest list for the target arch
  (ARM hosts need `linux/arm64`); a tag existing says nothing about arch.

## Command matrix

| Task | Command |
|---|---|
| daemon status | `docker info`, `sv status docker` / `systemctl status docker` |
| need group now | `sg docker -c 'docker ps'` |
| containers | `docker ps -a`, `docker logs --tail 100 <c>`, `docker exec -it <c> sh` |
| images | `docker images`, `docker image inspect <img>`, `docker history <img>` |
| compose | `docker compose config`, `ps`, `up -d`, `down`, `logs -f <svc>`, `pull` |
| build | `docker build -f <Dockerfile> -t <img>:<tag> .`, `docker compose build` |
| multi-arch | `docker buildx build --platform linux/amd64,linux/arm64 -t <img>:<tag> --push .` |
| registry inspect | `docker buildx imagetools inspect <img>:<tag>` |
| retag without rebuild | `docker buildx imagetools create -t <img>:new <img>:old` |
| disk | `docker system df`, `docker system prune -af` (verify first) |
| node-level k3s | `crictl ps -a` (not docker) |

## References

- `references/host-daemon.md` — install on Void/runit and others, daemon.json,
  storage driver, logs, ulimits, disk pressure, service supervision.
- `references/compose.md` — compose project layout, env, healthchecks, profiles,
  volumes, runit autostart, rebuild/rollback.
- `references/images-registry.md` — registry API without Docker, multi-arch
  checks, buildx drivers, GHCR/Docker Hub push, visibility quirks, extraction.
- `references/troubleshooting.md` — socket/permission, OOM, crash loops,
  ports, DNS, volumes permissions, disk full, stale containers.
- `references/security.md` — daemon exposure, group root-equivalence, dropped
  caps, read-only rootfs, image hygiene, secret handling.
