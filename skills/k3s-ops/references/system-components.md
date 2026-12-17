# k3s system components: who owns it

## Two mechanisms

1. **Addon** — plain YAML under
   `/var/lib/rancher/k3s/server/manifests/<component>/` on server nodes. k3s
   watches the directory and re-applies within ~30 s (touch the file to bump
   mtime if needed). Re-applied on every restart/boot — a `kubectl patch` of the
   live Deployment gets reverted, the manifest edit is the source of truth.
2. **HelmChart** — embedded chart rendered into a `HelmChart` CR in
   `kube-system`, owned by helm-controller. `helm upgrade` of that release is
   reverted by the controller on the next reconcile (days later, silently).

## Tell them apart

```sh
kubectl get helmcharts -A | grep -i <component>          # present = HelmChart
kubectl get deploy <component> -n kube-system \
  -o jsonpath='{.metadata.managedFields[*].manager}'
ssh <admin>@<master> "sudo ls /var/lib/rancher/k3s/server/manifests/<component>/"
```

`kubectl get helmcharts -A` empty ≠ none — the CRD is
`helmcharts.helm.cattle.io`; grep the component name.

## Addon fix

Edit the manifest on every server node (or at least the one whose addon
controller is active), wait ~30 s, then read the pod ARGS to prove the change
landed (a new pod with identical args = sed didn't match):

```sh
kubectl get deploy <component> -n kube-system -o jsonpath='{.spec.template.spec.containers[0].args}'
```

- `HelmChartConfig` has no effect on an Addon-managed component (no HelmChart to
  consume it).
- Some addons regenerate from k3s embedded assets on every k3s restart/upgrade
  (e.g. metrics-server manifest). Edit on the node is reverted again; a
  one-shot "After=k3s.service" unit fires while assets are still extracting. Use
  a repeating timer (OnBootSec=45s, OnUnitActiveSec=60s) running an idempotent
  script that polls for the file and guards with an anchored regex:
  `grep -qE -- "--flag=InternalIP,Hostname,ExternalIP[[:space:]]*$"` — an
  unanchored grep matches a mangled token that CONTAINS the wanted string and
  reports noop forever. Rewrite the whole token:
  `sed -i 's/--kubelet-preferred-address-types=[A-Za-z,]*/--kubelet-preferred-address-types=InternalIP,Hostname,ExternalIP/'`.
  Prove it heals by reverting the flag and watching it return in ~80 s.

## HelmChart fix (values override, not helm upgrade)

Precedence weakest → strongest: chart defaults → `HelmChart.valuesContent` →
`HelmChart.valuesSecrets` → `HelmChartConfig.valuesContent` →
`HelmChartConfig.valuesSecrets` → `HelmChart.set`.

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata: {name: traefik, namespace: kube-system}
spec:
  valuesContent: |-
    image:
      repository: docker.io/library/traefik
      tag: 3.x.y
```

- `spec.chart` on the HelmChart names the embedded chart version and
  `spec.valuesContent` the enforced values (including `image.tag`). Listed there
  = k3s is the owner.
- Undo a hand-rolled upgrade by deleting the controller's job
  (`kubectl -n kube-system delete job helm-install-<component>`), not by running
  helm again — the controller re-creates it with the chart it declares.
- To take ownership: `--disable=<component>` in k3s config (removes it) or a
  `<component>.yaml.skip` file in manifests (stops k3s managing it).
- Bundled chart is downloadable from the API for inspection:
  `kubectl get --raw '/static/charts/<chart>-<ver>.tgz' > /tmp/k3s.tgz`.

## HelmChart retry loop (forceConflicts without serverSideApply)

Symptom: `helm-install-<chart>` Job recreated every ~5-15 s and
`helm history` revisions seconds apart (counter into the thousands). Job error:
`forceConflicts enabled when serverSideApply disabled`.

```sh
kubectl -n kube-system get helmchart <name> -o jsonpath='{.spec}'
```

- Fix: remove `forceConflicts: true` from the static manifest
  (`/var/lib/rancher/k3s/server/manifests/<name>.yaml`) and patch the CR
  (`--type=merge -p '{"spec":{"forceConflicts":null}}'`).
- `spec.serverSideApply` does not exist in the CRD any more; patching it prints
  `unknown field` and fixes nothing.
- Delete accumulated failed release secrets keeping the deployed one (secrets
  are double-base64 gzip if inspect needed). A stray manifest hand-placed in
  the manifests dir loops identically — if the chart is not k3s-shipped and its
  CRDs/CRs are already managed elsewhere, remove the manifest and the HelmChart
  CR instead.

## Known fixes / cases (generalized)

- **metrics-server unreachable**: logs `Failed to scrape node ... context
  deadline exceeded` against ExternalIPs because kubelet address preference is
  `ExternalIP,InternalIP,Hostname`. Flip to `InternalIP,...` in the Addon
  manifest (above). Alert shape: `KubeDeploymentReplicasMismatch` +
  `KubePodNotReady` on `kube-system/metrics-server`, pod Running 0/1, readiness
  HTTP 500; `kubectl top` and HPAs dead. A `HelmChartConfig` for it has no
  effect (Addon-managed).
- **CoreDNS customization**: `cm/coredns` (Corefile + NodeHosts) is the k3s
  default; custom rules live in the SECOND ConfigMap `coredns-custom`
  (`*.server` / `*.override`, mounted at `/etc/coredns/custom`). Check the
  Deployment volumes before saying "no customization". Rewriting an external
  domain to a ClusterIP breaks pods that cannot reach ClusterIPs; prefer a
  `hosts` block to a node InternalIP.
- **kubeconfig cert expired** looks like a dead cluster: see
  `cluster-access.md`.
- **Ingress controller baseline**: capture HTTP codes of every served host
  BEFORE upgrading an ingress controller and compare after. A non-200 in the
  baseline is not a regression; fixing it is damage. Also confirm the WAF
  middleware object still exists AND is still referenced in Ingress annotations.
- **Prove version from the running pod**, not `helm list`: read
  `.spec.template.spec.containers[0].image` or the component's own version log.
- **Chart bump != image bump**: pinned `image.tag` in values survives
  `--reuse-values`; the chart moves and the binary stays. A `-f values.yaml`
  older than the cluster silently downgrades — read truth with
  `helm get values <rel> -n <ns> -a`.
- **Registry tag ceiling**: pick the target tag from the registry (and check
  both arches); mirrored images can be amd64-only. `rancher/mirrored-*` may not
  carry the tag the changelog recommends.
