# Rolling node maintenance and k3s upgrades

## Core rule: one node at a time

Never drain two nodes in parallel. Rolling pattern per node:

```sh
kubectl cordon <node>
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data --force
# update / reboot / replace binary
kubectl uncordon <node>
kubectl get node <node>            # Ready
kubectl get pods -A --field-selector spec.nodeName=<node>   # no restarts/crashloops
```

- Order = smallest blast radius first: worker hosting least critical apps → worker
  with stateful apps → control-plane last. Announce the order and stop between
  nodes for confirmation when the cluster hosts services that must stay up.
- Pure OS package updates that restart nothing do NOT need cordon/drain; drain
  is for reboot or network/service restarts.
- **Never relocate a pod yourself during node maintenance** (no deleting a
  single-replica CoreDNS "to save it" before reboot). If the destination node
  is still coming up, the pod stays Pending and cluster DNS dies, cascading into
  every app that resolves by name. Rebooting one node costs ~2 min of what runs
  on it; touching a singleton addon can cost the whole cluster.
- Map pods to nodes with jsonpath (see SKILL.md). List local-path PVC pods on
  the node first — they cannot reschedule and will sit Pending until it returns.
- After maintenance, check `restarts` counters and events, then report.

## Which nodes can be rebooted safely

```sh
kubectl get nodes -o json | jq -r '.items[] | .metadata.name as $n
  | .status.conditions[] | select(.type=="EtcdIsVoter" and .status=="True") | $n'
```

| Voters | Quorum | Nodes you may lose |
|---|---|---|
| 2 | 2 | none — fix the cluster first (add a server / convert) |
| 3 | 2 | 1 |
| 4 | 3 | 1 |

Back up etcd before touching a control-plane node:
`k3s etcd-snapshot` (or copy `/var/lib/rancher/k3s/server/db/snapshots/`).

## OS update per distro

- Determine distro with `kubectl get nodes -o wide` (OS-IMAGE) or by SSH.
- **Debian/Ubuntu**: `apt-get update && apt-get -y upgrade` (or `apt list
  --upgradable` first). Kernel/reboot packages require the drain→reboot cycle.
- **Void**: `xbps-install -Sun` then `xbps-install -Suvy` twice (see
  `void-linux-ops`). Kernel package needs a reboot to take effect.
- **openSUSE/SLES** (if k3s installed via RPM): package upgrade + restorecon.
- Do OS first, k3s second; reboot before moving to the next node when a kernel
  landed.

## Upgrading the k3s binary

Version skew: k3s (like k8s) allows agents at most one minor behind the servers.
Upgrade all servers, wait Ready, then agents one at a time.

1. Pick the target release from the release channel URL
   (`https://update.k3s.io/v1-release/channels/<channel>`), read release notes
   for breaking changes, and pin the version string (e.g. `v1.3x.y+k3sZ`).
2. Confirm image availability for the node arch before starting
   (`rancher/k3s:<ver>-k3sZ` is what SUC pulls; binaries come from the GitHub
   release or the install script with `INSTALL_K3S_VERSION`).
3. On the node: replace binary/package and restart the service for its
   supervisor (see `cluster-access.md`), or re-run the installer with the pinned
   version (keeps flags from config.yaml/env).
4. Verify from the cluster, not from the host:
   ```sh
   kubectl get node <n> -o jsonpath='{.status.nodeInfo.kubeletVersion}{"\n"}'
   kubectl get node <n> -o jsonpath='{.status.nodeInfo.containerRuntimeVersion}{"\n"}'
   ```
   Both must change; a "md5 matches" on the host proves nothing if the mount was
   wrong.

## "No SSH" upgrade via kubectl debug node

`kubectl debug node/<node>` mounts the host root at `/host` inside a privileged
pod. PodSecurity `restricted` blocks it unless the namespace is privileged:

```sh
kubectl create ns debug-temp
kubectl label ns debug-temp pod-security.kubernetes.io/enforce=privileged --overwrite
kubectl debug node/<node> -n debug-temp -it --image=busybox:1.36 -- sh
```

- `Warning: would violate PodSecurity ...` after labeling is ADVISORY; check
  `kubectl get pod -n debug-temp` instead of trusting the warning text.
- **HostPath mount on the host can be unstable**: check what is really mounted
  BEFORE writing anything:
  ```sh
  head -1 /host/etc/os-release        # must be the HOST distro, not the container's
  ```
  If it shows the container's own OS, the mount fell back to overlay — every
  write goes to the container, the binary "changes" and the node keeps the old
  version. Pods from a one-shot `kubectl debug node -it` command are reliable;
  long-lived pods with hand-written `hostPath: /` manifests can silently mount
  overlay. Guard with the check above and verify after restart from the API.
- Delete the debug namespace afterwards.

## Non-systemd (OpenRC/runit) upgrade pitfalls

- **Stock SUC/k3s upgrade images are supervisor-agnostic**: they signal the k3s
  process and the host supervisor respawns it. "SUC only works on systemd" is
  false.
- After an upgrade on OpenRC/runit hosts, k3s/agent can end up in a private
  mount namespace (`/` propagation private) with `/proc/<pid>/ns/mnt` different
  from `/proc/1/ns/mnt`. Symptom: NEW pods mounting hostPath (DaemonSet
  node-exporter, metrics-server) stick in `ContainerCreating` with
  `pivot_root .: invalid argument`; existing pods stay Running.
  - Diagnose: `readlink /proc/<pid>/ns/mnt` vs `/proc/1/ns/mnt`,
    `findmnt / -o PROPAGATION -n` inside the mount ns, `pgrep -x k3s-agent`
    (never `pgrep -f "k3s agent"` — matches your own shell).
  - Fix: clean restart of the service from the host (in the init namespace) —
    `rc-service k3s restart` / `sv restart k3s` (server) or `k3s-agent`
    (worker). `/` becomes shared again and hostPath pods schedule.
  - Band-aid `mount --make-rshared /` inside the process ns breaks pivot_root on
    other sandboxes — don't use it.
  - Prevent: wrap the service init script so every start runs in the init
    namespace (guard script), since SUC chroot/restarts can recreate the ns.
- Worker pods sharing local-path RWO PVCs stay Pending until that node is back —
  don't reroute them.

## Rollback thinking

- k3s has no kubectl-style binary rollback; downgrade = reinstall the older
  pinned version with the same config, nodes one at a time, servers first.
- Keep etcd snapshot + previous binary/package cached on each node before
  upgrading so rollback does not depend on the network.
