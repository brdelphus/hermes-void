# Docker security

## Daemon and socket

- Whoever can talk to `/var/run/docker.sock` is root-equivalent (can mount `/`
  via a privileged container). Treat membership in group `docker` as admin.
- **Never expose the daemon over TCP** (`-H tcp://0.0.0.0:2375`, especially
  without TLS). If remote access is really needed, TLS mutual auth on 2376 with
  firewall allowlist, or an SSH tunnel.
- Do not mount `docker.sock` into containers unless the container needs to
  control the host daemon (e.g. build agents/CI); a compromise there is host
  root. For a watchtower-like updater, scope what it can do.
- A service needing Docker from a runit script should run as root (group
  dropped by `chpst -u`/`su`) — that is not a security regression, the daemon is
  root anyway; limit what the script can do.
- Rootless Docker (`dockerd-rootless.sh` / `rootlesskit`) is an alternative to
  reduce blast radius, with networking/slirp4netns and limited privileged port
  support (use `net.ipv4.ip_unprivileged_port_start` or a proxy).

## Container hardening

- Run as non-root user in the image (`USER app`), numeric UID.
- `--read-only` rootfs + tmpfs for writable paths; `--cap-drop ALL` and add
  only needed caps.
- Avoid `--privileged`, host PID/net/network namespaces unless required.
- `security_opt: [no-new-privileges:true]`; seccomp default profile is fine.
- Minimal base images (distroless/scratch/alpine) reduce CVE surface.
- Pin image tags and prefer digests (`image@sha256:...`) for production;
  re-evaluate base image CVEs on a schedule (scan images in CI).
- Don't run untrusted images with host mounts.

## Secrets

- Runtime secrets via env file with mode 600 (`.env`, gitignored) or mounted
  secrets; never `ENV`/`ARG` in Dockerfile (visible in `docker history`).
- Compose `.env` is read by interpolation — don't print it (`compose config`
  shows secrets!). Use `--no-interpolate` if needed, and keep it out of logs/CI.
- A generated admin password must be persisted somewhere recoverable (volume file
  or secret manager) — never printed once and thrown away.
- Backup files and dumps contain data: encrypt at rest and keep them off the
  public interface.

## Network exposure

- Bind app ports to `127.0.0.1` and front them with a reverse proxy with TLS.
- Compose default network is reachable only inside the stack; avoid exposing DB
  ports.
- Firewall the host; a container port published on `0.0.0.0` bypasses the
  proxy's auth.
- For UDP apps, open only the needed port on the edge and via the proxy where
  possible.

## Host hygiene

- Keep the daemon and images updated from distro packages; check CVEs.
- Prune stopped containers/unused volumes defensively (verify what is unused
  before `--volumes`).
- One container runtime per host: a host running a Kubernetes node should use
  containerd/crictl, not Docker.
