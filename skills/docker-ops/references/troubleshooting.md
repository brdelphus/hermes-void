# Troubleshooting Docker

| Symptom | First checks |
|---|---|
| `permission denied ... /var/run/docker.sock` | user in group `docker`? `id -nG`; new group needs new process (`sg docker -c`); service under `chpst -u`/`su` loses supplementary groups → run as root |
| `Cannot connect to the Docker daemon` | `sv status docker` / `systemctl status docker`; daemon log; socket exists; `live-restore` semantics |
| container exits immediately | `docker logs <c>`, `docker inspect -f '{{.State.ExitCode}} {{.State.OOMKilled}}' <c>`; entrypoint/cmd wrong; config missing |
| exit 137 / OOMKilled | memory limit; host RAM; swap off; dmesg OOM |
| restart loop | `docker inspect` RestartCount; logs from before restart are lost unless log driver persists — check `docker compose logs` before `down` |
| healthy container but app fails | readiness/healthcheck path vs real route; port inside container; DNS between compose services (use service name) |
| port already allocated | `ss -tulpn | grep <port>`; compose port mapping; another stack |
| no internet from container | host forwarding (`net.ipv4.ip_forward=1`), firewall (DOCKER chain), DNS (`/etc/resolv.conf`), MTU on VPN |
| can't resolve other container | same compose network; default network; service name (not container_name unless set) |
| bind mount EACCES | container UID owns host path; `chown -R <uid>:<gid> <path>`; SELinux `:Z` |
| disk full | `docker system df`; json-file logs without rotation; build cache; unused images; volumes |
| stale/dead containers | `docker ps -a --filter status=exited`; `docker container prune` after checking |
| compose up recreates everything | config changed (env/image/volume); pin and use `up -d <svc>`; `--no-recreate` |
| orphan containers | `--remove-orphans`; renamed compose project |
| build kills the host | parallel compile OOM; limit build concurrency; check dmesg/dockerd exit |
| arm image won't run | `exec format error` → wrong arch; inspect manifest list; rebuild with buildx |
| k3s/CNI + Docker on same host | both manage iptables; pick one runtime per host |

## Useful diagnostics

```sh
docker info | grep -E 'Storage Driver|Cgroup|Logging Driver|Runtimes'
docker inspect <c> --format '{{json .State}}'
docker inspect <c> --format '{{json .HostConfig.Binds}} {{json .Mounts}}'
docker network inspect <net>
docker events --since 30m --until 0s --filter container=<c>
docker stats --no-stream
docker exec <c> sh -c 'ps aux; cat /etc/resolv.conf; env'
```

## Compose-specific debugging

- `docker compose config` — rendered config, catches bad interpolation and YAML.
- `docker compose ps -a` — includes exited/restarting.
- `docker compose logs --tail=200 <svc>` — compose captures logs even after
  container recreation (within project scope).
- `docker compose run --rm <svc> sh` — one-off shell with same env/volumes.
- A service with `profiles:` stays exited on purpose — not a failure.
- After a Docker daemon restart with `live-restore` off, all auto-restart
  policies bring containers back — verify health, not just `Up`.

## Log rotation missing -> disk full

Default `json-file` has no limit. Add daemon.json log-opts (see
`host-daemon.md`) or per-service `logging: {driver: json-file, options:
{max-size: "10m", max-file: "3"}}`. Existing containers keep old driver until
recreated (`compose up -d --force-recreate`).
