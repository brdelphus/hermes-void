# k3s upgrades: manual, SUC, channels, custom images

## System Upgrade Controller (SUC)

- Deployed as a Deployment in its own namespace (`system-upgrade`), usually via
  a bare manifest, so `helm list` empty does NOT mean absent:
  `kubectl get deploy -n system-upgrade`.
- Automation lives in `upgrade.cattle.io/v1` **Plan** objects. Zero Plans =
  automation off even if the controller runs. Never "reinstall" a controller
  that is already there; never assume Plans exist because the controller does.
- `spec.channel` must be a FULL URL:
  `https://update.k3s.io/v1-release/channels/stable`. A bare `stable` fails with
  `unsupported protocol scheme ""` and the plan never resolves.
- **`stable` lags.** Check the channel resolves to a version >= current before
  applying. Use per-minor channels (`v1.3x`) when moving to a new minor; a Plan
  that resolves to a lower version fails on image pull (`ErrImagePull` for the
  older tag) and can look like a broken image.
- Plan fields that matter:
  ```yaml
  apiVersion: upgrade.cattle.io/v1
  kind: Plan
  metadata: {name: server-plan, namespace: system-upgrade}
  spec:
    concurrency: 1
    cordon: true
    serviceAccountName: system-upgrade
    channel: https://update.k3s.io/v1-release/channels/v1.3x
    nodeSelector:
      matchExpressions:
        - {key: node-role.kubernetes.io/control-plane, operator: Exists}
    upgrade:
      image: rancher/k3s-upgrade:v1.3x.y-k3sZ   # or a custom image
      imagePullPolicy: IfNotPresent
  ```
  `concurrency: 1` for servers; `prepare` steps only if you know the entrypoint.
- `plan is not valid and resolved` / `ResolveFailed` = channel URL wrong, or the
  version in the channel cannot be resolved to an image tag.
- Upgrade pods stuck `ImagePullBackOff` = tag has no build for the node arch, or
  registry auth missing. Check the image manifest list per arch.
- After success, delete leftover upgrade Jobs and failed release Secrets; Plans
  stay and re-arm on the next channel change.
- **SUC version vs k3s version are separate layers**: bumping the controller
  manifest affects the controller only, no Plan runs. A request to "update the
  SUC" is not a cluster rollout.

## Custom upgrade image (non-systemd / special OS)

- The stock `rancher/k3s-upgrade` entrypoint (`/bin/upgrade.sh`) is
  supervisor-agnostic: it sends SIGTERM to k3s and waits for the host
  supervisor to respawn it (handles `supervise-daemon` parents too).
  Inspect it if in doubt: image entrypoint lives in a small layer;
  see `docker-ops/references/images-registry.md` for extracting layers.
- Build a custom image only when the host needs extra steps (binary path,
  package step, chroot, mount-ns guard). Keep the entrypoint contract:
  download/verify the target version, stop k3s, install, exit; the supervisor
  restarts.
- Multi-arch builds via buildx (`docker-container` driver), publish to a
  registry (GHCR/Docker Hub), then reference the digest/tag in the Plan
  `upgrade.image`. Pin tags, never `latest`.
- GHCR specifics: pushing with a personal token creates a PRIVATE user-scoped
  package that cannot be made public in place; public repo-linked packages come
  from pushing with the repo's `GITHUB_TOKEN` in Actions. See
  `docker-ops/references/images-registry.md`.

## Manual upgrade (no SUC)

- Servers first, one at a time; wait Ready + etcd healthy before next. Then
  agents one at a time.
- `systemctl`/`rc-service`/`sv` restart of `k3s` (server) or `k3s-agent`
  (agent). Verify node version from the API afterwards.
- Version skew: agents may be at most one minor behind servers.
- Keep an etcd snapshot and the previous binary/package before starting.

## k3s release facts worth checking

- Component versions shipped in a release are listed in the GitHub release
  notes (Traefik/CoreDNS/metrics-server etc.). `+` in the tag must be
  URL-encoded (`v1.3x.y%2Bk3sZ`) when querying the API.
- Embedded charts cannot be "latest": chart version follows the k3s version.
  If the image tag is already the newest the mirror carries, the next step is a
  k3s bump, not a chart bump.
- Mirrored images (`rancher/mirrored-*`) lag upstream; verify the tag exists
  for every node architecture before pinning it.
