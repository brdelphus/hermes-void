# Docker daemon on the host

## Install

- Prefer distro packages (`docker`, `docker-cli`, `docker-compose`,
  `docker-buildx`). `curl | sh` installers assume systemd and pull unpinned
  binaries.
- **Void Linux**: `xbps-install -Su docker docker-cli docker-compose` (check with
  `xbps-query -Rs docker`). Void's package installs a runit service
  `/etc/sv/docker/run`. Activate with
  `ln -s /etc/sv/docker /var/service/docker` and verify
  `sv status docker`. Service content is minimal — `dockerd` in foreground; if
  needed:
  ```sh
  #!/bin/sh
  exec 2>&1
  modprobe -q loop
  exec chpst -o 1048576 -p 1048576 dockerd
  ```
  (`-o`/`-p` raise nofile limit; `modprobe loop` ensures the loop module).
  Avoid touching `/etc/init.d/` — that is OpenRC compatibility, not runit.
- **systemd**: `apt/dnf/zypper` package, `systemctl enable --now docker`;
  drop-in overrides in `/etc/systemd/system/docker.service.d/`.
- **OpenRC**: `rc-update add docker default`.
- `id -nG` must list `docker` for the operating user; add with
  `usermod -aG docker <user>` (re-login or `sg docker -c '...'`).

## Daemon configuration (`/etc/docker/daemon.json`)

```json
{
  "log-driver": "json-file",
  "log-opts": {"max-size": "10m", "max-file": "3"},
  "live-restore": true,
  "data-root": "/var/lib/docker"
}
```

- `log-opts` rotation is not the default — without it json-file grows until the
  disk is full.
- `live-restore: true` keeps containers running across daemon restarts
  (not supported with swarm mode).
- Avoid `"iptables": false` unless you manage rules yourself.
- `data-root` on a separate filesystem is fine; Docker needs overlay2 support on
  it (ext4/xfs with d_type enabled).
- Restart after config change; validate JSON (`python -m json.tool`).

## Storage and disk

- `docker system df` breaks down images/containers/volumes/cache.
- `docker system prune` removes stopped containers, unused networks, dangling
  images and build cache — `-a --volumes` also removes unused images and volumes.
  Read the list before `--volumes`: unused volume = data that may be needed.
- Build cache can be the largest item: `docker builder prune` (or `--keep-storage`).
- Old containers in `Exited (0)` pile up with repeated `compose up` without
  `down` — clean deliberately.
- On a k3s node, container storage is containerd (`crictl images`), not Docker.

## Logs

- `docker logs -f --tail 200 <c>`, `docker compose logs -f <svc>`.
- Docker container logs go to the json-file driver (rotated per daemon.json), not
  to syslog/journal/socklog. For host-level daemon logs, read the supervisor log:
  `svlogd` dir under `/var/log/` on runit or `journalctl -u docker` on systemd.
- Timestamps with `docker logs -t`; previous run of a replaced container is gone
  unless a log driver preserves it — check compose project logs before recreating.

## Limits and OOM

- `--memory`, `--cpus` or compose `deploy.resources` / `mem_limit`/`cpus`.
- OOM killer inside container kills the process → exit 137. `docker inspect`
  shows `OOMKilled: true` and `ExitCode: 137`.
- `docker stats` for live usage; host `free -m`/`dmesg` for kernel OOM evidence.
- On systems without swap, a large build parallelizes past RAM and the kernel
  kills `dockerd`/build — limit concurrency in build (see images-registry).

## Service supervision pattern

Run `docker compose up <services>` (WITHOUT `-d`) in the foreground inside a
supervisor runit service so the supervisor can restart/stop the stack:

```sh
#!/bin/sh
exec 2>&1
until docker info >/dev/null 2>&1; do sleep 2; done
cd /srv/<stack> && exec docker compose up api worker
```

- Run as root (see SKILL.md on groups).
- `sv stop <svc>` signals compose, which stops the containers.
- Wait for `docker info` in the run script: on boot the daemon may start after
  the stack service.
- A stack that has `restart: always` in compose respawns by itself at boot,
  which conflicts with a supervisor and makes "removing the dir" look like it
  didn't stop anything — pick ONE mechanism per stack.
