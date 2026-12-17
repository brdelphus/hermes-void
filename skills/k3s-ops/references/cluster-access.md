# Cluster access, addresses and supervisor

## kubeconfig discipline

- One file per cluster (`~/.kube/clusters/<cluster>.conf`) with a distinct
  context and user name. Export `KUBECONFIG` or pass `--kubeconfig` in EVERY call.
- k3s writes `/etc/rancher/k3s/k3s.yaml` with `https://127.0.0.1:6443` and
  context `default`. When copying it out, replace the server with a reachable
  node/VIP address and rename the context/user to the cluster name.
- The client cert inside copied kubeconfigs has ~1 year validity. When every
  `kubectl` returns `You must be logged in to the server`, the API answered —
  the client cert expired. Compare with the master's live cert
  (`/var/lib/rancher/k3s/server/tls/client-admin.crt`) and re-pull a fresh
  kubeconfig. `Permission denied`/`Unauthorized` from the apiserver is NOT a dead
  cluster; check the cert before restarting anything.
- Keep a copy per server node (`<cluster>-<node>.conf`). A kubeconfig pointing
  at a dead node costs ~30 s per command and prints `Unable to connect` noise.
  Swap the server in a COPY:
  ```sh
  cp $K /tmp/alt.conf && sed -i 's|https://<dead>:6443|https://<alive>:6443|' /tmp/alt.conf
  kubectl --kubeconfig /tmp/alt.conf get nodes
  ```
- Structural fix for one-endpoint fragility: TCP load balancer (HAProxy with
  health check) or a VIP in front of the servers, not "point at another node".

## SSH to nodes

- The SSH account is **per cluster/infra**, not global. Read it from the
  cluster's config/Terraform output; don't try keys from another fleet.
- Prove offered auth methods before generating keys:
  ```sh
  ssh -o PreferredAuthentications=none -o BatchMode=yes <user>@<host> true
  # Permission denied (publickey). -> publickey only
  ```
- Classify the failure before touching keys:

  | Symptom | Meaning |
  |---|---|
  | `Connection timed out` / `No route to host` | network/firewall/dead host — not auth |
  | `Connection refused` right after attempts | nothing listening, or rate-limit/fail2ban ban — wait minutes |
  | banner then reset, `Not allowed at this time` | pre-auth rejection: wedged host or wrapper |
  | `Permission denied (publickey)` | host reachable; wrong user/key — only now try keys |

- Space attempts out; bursts convert a denied key into a temporary ban.
- `known_hosts` having an entry proves access worked from that machine at some
  point; if no current key authenticates, ask for the access path.
- Don't parse stderr as output: `ssh ... 2>&1 | head -1` returns the
  "Permanently added" warning. Use `2>/dev/null` and the exit code.
- Key-only policy lives in `sshd_config` AND drop-ins (`sshd_config.d/*`);
  drop-ins win. Audit with `sshd -T` on each node, compare, and change with a
  single config source.

## Supervisor and service names

```sh
cat /proc/1/comm                 # systemd | init (openrc) | runit — only proof
kubectl get node <n> -o jsonpath='{.status.nodeInfo.osImage}'
```

- **systemd**: `systemctl restart k3s` (server) / `k3s-agent` (agent).
- **OpenRC**: `rc-service k3s restart` / `rc-service k3s-agent restart`.
- **runit**: unit dir `/etc/sv/k3s{,-agent}/run`, active symlink
  `/var/service/<svc>` → `/etc/runit/runsvdir/default/`. Swap by moving the
  symlink; `runsv` starts it immediately, no reboot, no `rc-update`.
- `rc-service`/`rc-update` binaries existing does NOT mean OpenRC is init
  (Void ships a runit service named `openrc` for compatibility).
- On a worker, `systemctl is-active k3s` reports inactive even when healthy —
  the unit is `k3s-agent`.

## Node registration addresses (dual-stack)

k3s CCM filters node addresses by `node-ip` / `node-external-ip`: every IP in
those fields marks its type and discards other addresses of the same type.

- No node-ip/node-external-ip → InternalIP only, no ExternalIP.
- Same IPv6 in both fields → ExternalIP type taken by the v6, public IPv4
  dropped.

Working pattern (both families, no collision):

```yaml
# /etc/rancher/k3s/config.yaml
node-name: <name>
node-ip: "<priv-v4>,<overlay-v6>"          # overlay v6 (cni0) != external
node-external-ip: "<public-v4>,<global-v6>"
```

- On first join `cni0` may not exist yet. Join with a temporary internal v6
  (or v4 only), wait for the CNI interface, then rewrite `node-ip` and restart
  the service (two-phase). On a server, rewriting only the `node-ip` line keeps
  the etcd member address (v4) intact.
- After joining a worker on clusters using an ingress DaemonSet with a
  nodeSelector, label the node accordingly (`node-role.kubernetes.io/worker=""`,
  and the selector label the chart expects) or the ingress won't schedule there.
- Verify: `kubectl get nodes -o wide` shows both ExternalIPs;
  `kubectl get nodes -o jsonpath='{.items[*].status.addresses}'`.
- Script drift: live config.yaml often carries options the bootstrap template
  doesn't (metrics flags, flannel backend/iface, masq, embedded binaries). Fold
  manual state back into the template so reprovision matches reality.
- Even-numbered etcd (2 servers) has quorum 2 = zero fault tolerance. Prefer 3,
  or keep extra nodes as agents.
- Server→agent conversion: removing the old service is mandatory (both
  supervisors: remove symlink/unit AND disable), otherwise the server unit
  starts at next boot alongside the agent.
