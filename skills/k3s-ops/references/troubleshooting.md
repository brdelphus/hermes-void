# Troubleshooting k3s

## Decision tree: node NotReady / unreachable

1. **API alive?** Probe 6443 on every server:
   `timeout 3 bash -c 'echo >/dev/tcp/<ip>/6443'`. If the kubeconfig endpoint is
   dead, switch to a live server in a copy and keep reading state.
2. **What do the two clocks say?** `Node.Status` conditions
   (`lastHeartbeatTime`) vs `kube-node-lease` renewTime. Stale Node.Status +
   fresh lease = ailing host; both stale = dead host; Ready but no lease = kubelet
   issue.
3. **6443 open + SSH rejected pre-auth (banner/reset) + ICMP ok** → wedged host
   with live kubelet (see below).
4. **6443 + 22 + ICMP all dead** → guest/hypervisor failure. No kubelet to exec
   into — go to the provider console/API (reset/restart instance), not to
   privileged pods (`kubectl exec` on a pod pinned there hangs).
5. **All dead but load/RAM/disk fine** → possible SSH flood exhaust (password
   auth on, world-open 22, many btmp writes) — check from provider console.

## Wedged node with live kubelet

Symptoms: pre-auth SSH rejection for every user, high load average with low CPU
usage, new pods on that node stuck ContainerCreating with sandbox RPC errors.

- Diagnose via a privileged pod pinned with `nodeName` (bypasses cordon;
  scheduler still sees Ready because status is stale), `hostPID: true`,
  `hostNetwork: true`, `hostPath /` mounted:
  ```sh
  kubectl exec -n <priv-ns> <pod> -- nsenter -t 1 -m -u -i -n -p -- sh -c '
    uptime; ps -eo wchan | tail -n +2 | grep -v "^-$" | sort | uniq -c | sort -rn | head
    dmesg | grep -iE "hung task|rtnl|netlink|blocked on a mutex" | tail'
  ```
  If exec hangs, the node is beyond live diagnosis — recover via reboot.
- **Before rebooting a server, check etcd voters** (quorum math in
  `node-maintenance.md`). With 2 voters, promote a worker to server first.
- **Never force-delete Terminating pods of a dead node**; they resolve when the
  node recovers or is deleted/re-registered.
- Reboot paths in order: SSH → provider API reset → privileged pod with
  `chroot /host /sbin/reboot` (nsenter alone often exits 0 silently because root
  is still the container's; `mount --rbind /host /host; chroot /host ...` works).
  sysrq trigger is last resort.
- Verify: `bootID` changes, SSH accepts, node Ready, then `uncordon`. Pods with
  local-path PVCs schedule again only after uncordon.
- Fleet note: nodes sharing a kernel image share the bug — report the whole fleet
  exposure, not one node.
- Close the hole: restrict 22 at provider firewall; key-only auth; verify
  passwordless sudo works BEFORE reloading sshd config.

## Promote worker to server (k3s, no data loss)

1. Mirror critical config from an existing server (`cluster-cidr`,
   `service-cidr`, `cluster-dns`, `secrets-encryption`, `flannel-*`,
   `supervisor-metrics`, `kube-*-expose-metrics`) — mismatch is refused.
2. Copy apiserver support files from a server node:
   `/var/lib/rancher/k3s/server/{psa,audit,eventconfig}.yaml`.
3. Use the SERVER token (`/var/lib/rancher/k3s/server/token`, starts `K10`), not
   the agent token.
4. Point `server:` at a HEALTHY server. Swap agent service for server service
   according to the real init (agent unit dir/run → server unit dir/run).
5. Confirm `EtcdIsVoter=True` and Ready before rebooting any other node.
- flannel error `failed to find IPv4 address for interface <if>`: address left
  `deprecated` (`preferred_lft 0sec`) → `ip addr change <ip>/<plen> dev <if>
  preferred_lft forever valid_lft forever`, or drop `flannel-iface`.

## Workloads

| Symptom | First checks |
|---|---|
| `Pending` | `describe pod` events: Insufficient cpu (overcommit), unschedulable (taints/affinity), PVC node-affine |
| `ContainerCreating` | events; CNI; for hostPath pods `pivot_root .: invalid argument` → mount-ns issue (non-systemd) |
| `CrashLoopBackOff` | `logs --previous`; app exits on startup and counts restarts from before; check dependency (DB down → dependent loops) |
| `ImagePullBackOff` | tag exists for arch, registry auth secret, typo |
| `OOMKilled` | container limit; empty resources |
| `Running 0/1` | readiness probe wrong path/port (see apps.md) |
| `Terminating` forever | node dead, finalizers |

- `CrashLoopBackOff` on a pod whose dependency lives on a dead/downed node is
  NOT a worker bug: recover the node, the pod returns. A pod `restarts` counter
  frozen high keeps alerting — delete the pod after recovery to reset it.
- Single-replica CoreDNS outage cascades (`rabbitmq`, `postgres`, `grafana`
  unknown/loop) — restore DNS first, then the rest.
- `kubectl describe` events are the cheapest source; `--previous` logs for
  crashed containers.

## Service/network

- Backend behind a VPN peer: Service ClusterIP without selector + Endpoints
  pointing the peer IP + a route DaemonSet; failures show as 504/502 at ingress
  with healthy backend — debug the VPN pod iptables/ACL order (ESTABLISHED accept
  before DNAT/ACL).
- Middleware reference across namespaces uses `<ns>-<name>@<provider>` form; the
  wrong form makes the router die with 404 "middleware does not exist".

## Cluster-level quick checks

```sh
kubectl get --raw='/readyz?verbose'        # API health
kubectl get cs                              # deprecated but shows controller health
kubectl -n kube-system get pods
kubectl get events -A --sort-by=.lastTimestamp | tail -30
```
