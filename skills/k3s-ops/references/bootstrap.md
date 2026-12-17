# Bringing up a k3s cluster from scratch

## Before installing

- Fixed hostnames, static/known IPs, NTP synced, swap off (or tolerated per k3s
  version), kernel modules `overlay br_netfilter`, sysctls `ip_forward=1`,
  `bridge-nf-call-iptables=1`.
- Decide datastore: embedded etcd (HA, 3 or 5 servers — never 2), SQLite
  (single server), external DB. Decide CNI (flannel default, Cilium if needed),
  `cluster-cidr`/`service-cidr`, `cluster-dns`, `secrets-encryption`, TLS SANs.
- Collect in a single config file per node (`/etc/rancher/k3s/config.yaml`)
  rather than long flag lists on the command line:
  ```yaml
  node-name: <name>
  server: https://<vip-or-first-server>:6443   # agents and extra servers
  token: file:/etc/rancher/k3s/join-token     # or env K3S_TOKEN
  tls-san:
    - <api-dns>
    - <vip>
  cluster-init: true          # first server only (embedded etcd)
  disable:
    - traefik                 # if bringing your own ingress controller
  ```
  `cluster-init` and `disable` are chosen once; changing critical values later
  (cluster-cidr, service-cidr, cluster-dns, secrets-encryption, flannel backend,
  metrics exposure) is not supported across servers — keep them identical from
  day one.

## Install and join

1. Install the binary from the pinned release (version, not `latest`). On
   non-systemd hosts, write a runit/OpenRC service or use the official installer
   output as reference, then verify `cat /proc/1/comm` matches what you wrote.
2. First server: start, wait for `/etc/rancher/k3s/k3s.yaml`, then
   `kubectl get nodes`. Enable `secrets-encryption` from the start.
3. Copy the kubeconfig out, rewrite the server URL, rename context/user.
4. Additional servers with the same critical config + `server:` pointing at a
   healthy server (a VIP or load balancer once several exist).
5. Agents: `server:` + token (server token also works for agents). Join one at
   a time and watch `kubectl get nodes` until Ready.
6. Labels/taints: control-plane taint (if desired), worker role label, ingress
   nodeSelectors. Remember k3s control-plane nodes have NO taint by default.

## Post-install validation

```sh
kubectl get nodes -o wide
kubectl get pods -A
kubectl get helmcharts -A           # k3s-shipped components
kubectl get storageclass            # local-path (+ retain class if created)
```

- Create a `local-path-retain` StorageClass (`reclaimPolicy: Retain`) or mark
  critical PVCs, because default local-path deletes the PV directory when the
  PVC is deleted.
- PodSecurity: k3s installs `restricted` defaults for new namespaces. Have the
  exemption list (`/var/lib/rancher/k3s/server/psa.yaml` on the server node) or
  label namespaces privileged as needed (see `apps.md`).
- Set up node-level and etcd backups before the first app:
  ```sh
  k3s etcd-snapshot --dir /var/lib/rancher/k3s/server/db/snapshots   # local
  # plus off-node copy (restic/S3) of that directory and the cluster git repo
  ```
- Monitoring/watcher: ensure scrape targets only cover real metrics — k3s
  embeds controller-manager/scheduler/kube-proxy without metrics servers, so
  those "down" alerts are permanent false positives.

## Hardening checklist

- SSH key-only (`PasswordAuthentication no`, `PermitRootLogin no`), restrict 22
  at the provider firewall, allow only the admin path.
- API 6443 exposed only where needed; a public 6443 with password auth and no
  rate limit gets flooded.
- Firewall: node-to-node (all CNI/kubelet ports), 6443 from admin/LB, app ports
  only through the ingress controller.
- Run one init per host and document it; mixed supervisors break "restart the
  service" scripts.
