---
name: k3s-ops
description: "Use when operating k3s: nodes, upgrades, workloads."
version: 1.0.0
author: Valéria
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [k3s, kubernetes, upgrades, etcd, helm, node-maintenance, suc, troubleshooting]
triggers:
  - "k3s"
  - "upgrade k3s"
  - "node NotReady"
  - "cordon drain"
  - "helm upgrade"
  - "system-upgrade-controller"
  - "etcd quorum"
  - "kubeconfig"
---

# k3s Operations (umbrella)

## When to Use

Use for any task on a k3s (or plain Kubernetes) cluster: bringing up a new cluster,
joining nodes, node OS or k3s version upgrades, system components (Traefik, CoreDNS,
metrics-server, local-path), deploying or upgrading apps with Helm/manifests,
backups, drift/inventory/capacity audits, and diagnosing NotReady or wedged nodes.
Also load it when a cluster is only one layer of a bigger task (migration, image
build, ingress/cert work, mail/database app maintenance).

Single entry point for operating k3s.

## Ground rules

- **Always name the kubeconfig.** One file per cluster under `~/.kube/clusters/`
  and explicit `KUBECONFIG=` / `--kubeconfig`. Implicit context silently targets
  the wrong cluster and every command looks plausible.
- **Prove the supervisor before choosing a service command.** Cluster nodes may
  run systemd, OpenRC or runit. Server unit is `k3s`; agent unit is `k3s-agent`
  — `k3s-server` is not a service name. On runit: `/etc/sv/k3s{,-agent}/run` and
  `/var/service/<svc>` symlinks. `cat /proc/1/comm` is the only proof of init.
- **Present the plan before destructive work** (drain, reboot, upgrade, node
  removal, namespace delete) and wait for confirmation. State which node hosts
  what and the order (smallest blast radius first).
- **One node at a time.** Never drain two nodes in parallel. Servers/etcd go last
  and only after checking quorum math (2 voters = zero tolerance).
- **Never `rm -rf /var/lib/rancher/k3s`.** Local-path PVs live in
  `/var/lib/rancher/k3s/storage/` and contain real data.
- **Know who owns a resource before touching it.** k3s manages system components
  as Addon manifests or HelmCharts; a hand `helm upgrade` on a k3s-owned release
  is reverted later, silently, on some restart.
- **Don't trust `-o wide` columns for node mapping.** `kubectl get pods -o wide`
  shifts columns when RESTARTS is wide. Use `-o jsonpath` (pods by node).
- **Verify image architecture before scheduling.** Check the manifest list for
  `linux/arm64`/`linux/amd64`; a tag existing in one arch says nothing about the
  other.
- **Git is the source of truth for manifests; the cluster is the source of truth
  for state.** Dump before you edit, diff before you upgrade.
- **No secrets in versioned files.** `.env` (gitignored) or a Secret created from
  it; never credentials in README/markdown/values committed.

## Command matrix

| Task | Command |
|---|---|
| nodes / versions | `kubectl get nodes -o wide`, `kubectl version` |
| pods by node | `kubectl get pods -A -o jsonpath='{range .items[*]}{.spec.nodeName}{"\t"}{.metadata.namespace}{"/"}{.metadata.name}{"\t"}{.status.phase}{"\n"}{end}'` |
| pods on one node | `kubectl get pods -A --field-selector spec.nodeName=<node> -o wide` |
| cordon / drain / uncordon | `kubectl cordon <n>` · `kubectl drain <n> --ignore-daemonsets --delete-emptydir-data --force` · `kubectl uncordon <n>` |
| etcd voters | `kubectl get nodes -o json \| jq -r '.items[]\|select(.status.conditions[]\|select(.type=="EtcdIsVoter" and .status=="True"))\|.metadata.name'` |
| API probe | `timeout 3 bash -c 'echo >/dev/tcp/<ip>/6443'` |
| release values (truth) | `helm get values <rel> -n <ns> -a` |
| release manifest | `helm get manifest <rel> -n <ns>` |
| system charts | `kubectl get helmcharts -A` |
| node lease | `kubectl get lease -n kube-node-lease` |
| rollouts / events | `kubectl rollout status deploy/<d> -n <ns>`, `kubectl get events -n <ns> --sort-by=.lastTimestamp` |
| top / requests | `kubectl top nodes` vs `kubectl describe node <n> \| grep -A6 'Allocated resources'` |

## Upgrade order

1. Back up etcd (or full state dump) and the cluster's git manifests.
2. OS packages on one node at a time (cordon → drain → update → reboot → Ready
   → uncordon). Servers last; workers before servers if the OS bump needs reboot.
3. k3s version: servers first (all ready), then agents one by one. Verify
   `kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name} {.status.nodeInfo.kubeletVersion}{"\n"}{end}'`
   after each.
4. System components follow the k3s version (charts are embedded); apps last.

## References

- `references/cluster-access.md` — kubeconfigs, cert expiry, SSH per cluster,
  node address registration (dualstack), supervisor detection.
- `references/bootstrap.md` — new cluster: server flags, join, labels,
  validation, hardening, etcd sizing.
- `references/node-maintenance.md` — rolling OS updates and k3s binary
  upgrades, cordon/drain, no pod relocation, quorum, reboot verification.
- `references/upgrades.md` — manual k3s upgrade without SSH, non-systemd nodes,
  mount-namespace pitfall, System Upgrade Controller (Plans, channels, custom
  images, GHCR).
- `references/system-components.md` — Addon vs HelmChart ownership,
  HelmChartConfig precedence, metrics-server/CoreDNS fixes, retry loops,
  expired client cert.
- `references/apps.md` — deploying and upgrading apps: PodSecurity labels,
  ingress/TLS, storage classes, Helm upgrade discipline, probes, ARM images.
- `references/storage-backup.md` — local-path semantics, PVC immutability,
  app backups (pg_dump, volumes, restic), orphan cleanup.
- `references/troubleshooting.md` — NotReady and wedged nodes, SSH error
  classification, privileged diagnostic pod, Pending/OOM, CrashLoop chains.
- `references/audit.md` — inventory, overcommit, drift, reconstructible dump.
