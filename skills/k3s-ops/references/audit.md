# Audits: inventory, capacity, drift, reconstructible dump

## Inventory (versions and update state)

```sh
kubectl version
kubectl get nodes -o wide
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name} {.status.nodeInfo.osImage} {.status.nodeInfo.kernelVersion} {.status.nodeInfo.kubeletVersion}{"\n"}{end}'
kubectl get helmcharts -A
helm list -A
kubectl get pods -A -o json | python3 -c "import sys,json; d=json.load(sys.stdin); print(sorted({c['image'] for p in d['items'] for c in p['spec'].get('containers',[])}))"
```

- Latest k3s: read `https://update.k3s.io/v1-release/channels/<channel>` (full
  host) or the GitHub releases API; encode `+` as `%2B`.
- OS packages: per-node package manager query (`apt list --upgradable`,
  `xbps-install -Sun`), in parallel, no changes.
- Report: cluster version, node versions/kernel, pending OS updates, component
  versions (from running pod images, not helm chart strings).

## Capacity / overcommit

1. Allocatable per node:
   `kubectl get node <n> -o jsonpath='{.status.allocatable.cpu}{" "}{.status.allocatable.memory}{"\n"}'`
   (already discounts kubelet reservations).
2. Sum limits and requests per container across pods:
   ```python
   # iterate pods -> containers -> resources.limits/requests cpu & memory
   ```
3. Interpret: limits = ceiling (throttling at the ceiling); requests =
   reservation (scheduling). Overcommit on limits is normal; overcommit on
   requests causes Pending.
4. Confirm throttling per container with rate over [1m] (5m carries residue from
   previous pods):
   `rate(container_cpu_cfs_throttled_periods_total{pod="<p>"}[1m]) / rate(container_cpu_cfs_periods_total{pod="<p>"}[1m])`
5. Decide: cut absurd limits/requests first, scale only after. Check cloud quota
   (e.g. free tier limits) before proposing a new node.

- Gauge vs request mismatch is the signature: `kubectl top nodes` low (15-25%)
  and `describe node → Allocated resources` at 80-97% = oversized requests.
- Pending with `Insufficient cpu` during rollout while usage is low = old pod
  still holds the request; cutting the request unblocks immediately.

## Drift audit (release vs live, repo vs cluster)

- `kubectl diff -f <file>` shows noise: filter `deployment.kubernetes.io/revision`,
  `generation`, `resourceVersion`, `creationTimestamp`, `uid`, `managedFields`,
  `meta.helm.sh/*`, `checksum/*`, `caBundle`, Secret values and hook Jobs.
- Real drift example: live image changed via `kubectl set image`, release still
  old → align values to reality, document that `helm upgrade` needs the chart.
- `helm get values <rel> -a` vs the repo file: diff before any upgrade.
- Some drift fixes need no restart (PVC volumeName, ingress labels); pod template
  changes trigger a rolling restart — schedule for maintenance windows.
- k3s CoreDNS mod lives in `coredns-custom`, not `coredns` Corefile.

## Reconstructible dump (cluster -> files)

1. Collect per kind: `kubectl get <kind> -A -o json` (cluster-scoped without
   `-A`) for: deploy, sts, ds, cronjob, svc, cm, secret, sa, pvc, ingress,
   ingressroute, middleware, clusterissuer, certificate, servicemonitor,
   prometheusrule, networkpolicy, pdb, role, rolebinding, namespace, crd,
   storageclass, pv, priorityclass, ingressclass, clusterrole, clusterrolebinding.
   Suppress stderr for kinds absent in the cluster.
2. Sanitize each object: drop `status`, `uid`, `resourceVersion`, `generation`,
   `creationTimestamp`, `managedFields`, `selfLink`, last-applied annotation.
   PVC: keep `accessModes`, `storageClassName`, `volumeName`, `resources`.
   Service: drop `clusterIP`/`nodePort`. Secret: masks in `stringData`.
3. Layout: `00-namespaces` → `10-crds` → `20-cluster-scoped` →
   `ns/<ns>/{10-core,20-workloads,30-net,40-other}`. Helm releases: two files
   per release (`values.yaml` and `values-all.yaml`) plus `releases.tsv`
   (namespace, release, chart, version, app, status, origin).
4. `apply.sh` per cluster with `--dry-run=server`; CRD/cluster-scoped big files
   applied with `--server-side --force-conflicts`.
5. Prove: `kubectl apply --dry-run=server` on 2-3 namespaces, expecting zero
   errors, counting configured/unchanged/created.

### Details that prevent rework

- Chart version/origin come from the release Secret
  (`kubectl get secret -n <ns> -l owner=helm,name=<rel> -o json`, highest
  `version` label → `base64 -d | base64 -d | gzip -d` → `.chart.metadata`), not
  from `helm list` (which truncates `traefik-41.6.101+up41.6.1`) and not from a
  directory name.
- `helm list -o json` can return empty on a flaky remote kubeconfig — retry until
  output > 100 bytes; a single pass silently drops releases.
- A leftover-sounding name (`*-postgres16`) may be the live one: prove with
  `helm get manifest <rel> | grep <name>` before calling it orphan.
- Missing `managed-by=Helm` label doesn't prove manual (could be kustomize or
  manual); check the release manifest.
- Skip objects the cluster recreates (cert-manager TLS secrets, operator-managed
  configmaps, SA tokens, StatefulSet PVCs, CronJob job children) or the dump
  drowns in noise.
