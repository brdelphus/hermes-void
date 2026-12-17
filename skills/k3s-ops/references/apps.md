# Deploying and upgrading applications

## New app checklist

1. **Namespace + PodSecurity**: a new namespace defaults to `restricted`. Any pod
   with `hostNetwork`, `runAsUser: 0` etc. is rejected unless the namespace is
   labeled:
   ```sh
   kubectl label ns <ns> pod-security.kubernetes.io/enforce=privileged \
     pod-security.kubernetes.io/audit=privileged pod-security.kubernetes.io/warn=privileged
   ```
   Cluster-wide exemption list lives in
   `/var/lib/rancher/k3s/server/psa.yaml` (generated at boot); editing the live
   file needs a k3s restart — prefer the namespace label.
   If a `helm install` failed only on PSA, do NOT uninstall: label the namespace
   and re-run the same command as `helm upgrade --install`.
   Prefer keeping charts restricted-ready (non-root user, dropped caps,
   `NET_BIND_SERVICE` for 80/443) instead of privileged.
2. **Ingress + TLS**: pick the cluster's real IngressClass (not a copy from
   another stack), issuer via cert-manager DNS-01 (or the cluster's issuer), and
   the site's standard middleware (WAF). Missing the standard middleware on a
   public ingress is a bug, not an option. Verify `kubectl get certificate -n <ns>`.
   For a brand-new domain, publish DNS delegation FIRST; then the Ingress. With
   the zone only internal, DNS-01 loops Orders/Challenges and the cert never
   becomes Ready. Delete ingress+certificate+order+challenge from the ns and
   retry after delegation.
3. **UDP**: expose through the ingress controller (DaemonSet with hostPort or
   LoadBalancer), never ad-hoc hostPort/DNAT on an app pod. DNS can round-robin
   all nodes only if the backend is reachable from every node; backends behind a
   VPN peer are reachable only from the node running the VPN pod → point DNS at
   that node only.
4. **Storage**: default local-path (RWO, node-affine, deletes with PVC) or a
   retain StorageClass for data that must survive. No distributed storage is
   installed unless you built it.
5. **Images**: confirm multi-arch before scheduling; pin tags; GHCR needs a pull
   token/secret for private images.
6. **Timing**: small nodes pull images in tens of seconds each; a chart with
   several images can pass 10 min. Run installs/upgrades detached (background
   with notify/log), not foreground with tight timeout.
7. **Backup is part of install**: database dump + volume backup on day one.

## Helm discipline

- `helm repo update` before resolving any target version.
- Prove what the bump CHANGES: `helm template` old vs new and diff the rendered
  output; filter k8s noise (`resourceVersion`, `uid`, `managedFields`,
  annotations with checksums, `caBundle`).
- Read release notes and breaking-change sections before a major bump; migration
  steps for DB-backed apps come first.
- `--reuse-values` keeps old values, including pinned image tags — a chart bump
  may not move the image. Read truth with `helm get values <rel> -n <ns> -a`;
  never feed a stale `-f values.yaml` back (it downgrades silently).
- CRDs are NOT upgraded by Helm: `crds.enabled: false` + `kubectl apply` of the
  CRD file; with `extraObjects` needing CRDs, install in two phases.
- `helm template` needs `--api-versions` when the chart renders CRs
  (`monitoring.coreos.com/v1`, `traefik.io/v1alpha1`, etc.).
- Failed releases recover with another `helm upgrade --install`; no need to
  uninstall. Stuck hooks: check hook Jobs.
- Deploy pins belong in the values file, not `--set` at upgrade time (a later
  `-f values.yaml` drops the pin).
- `helm get manifest` is the way to see what a release really owns; a missing
  `app.kubernetes.io/managed-by=Helm` label doesn't prove an object is manual.
- Never delete image tags without auditing consumers: `helm get values -a` on
  every release and `kubectl get pods -o jsonpath='{..image}'` across clusters,
  repoint living tags, then delete.

## Probes and health

- Probe path varies by build (image flavour / version). A wrong path = 404 →
  Running 0/1 forever while app works. Find the real route inside the container
  (`grep` route strings in the bundle, `curl` from inside the pod) and fix the
  probe rather than swapping the image.
- API version prefixes also vary (`/v2/...` vs `/v1/...`); test before declaring
  broken.
- Verify end-to-end from INSIDE the cluster (exec/curl to the Service) — local
  port-forward can hit a different service or be occupied.
- A pod `Running` proves nothing: close with the real endpoint response.

## Resources

- Always set sane requests; empty resources means the scheduler can throttle or
  OOM unpredictably.
- Pending with `Insufficient cpu` while `kubectl top` shows low usage = request
  oversizing (old pod holds old request during rolling update). Fix the request,
  not the node.
- `kubectl rollout status` dying with `network is unreachable` is a watch
  failure, not a failed patch — check `get deploy` / `get pods` before
  re-applying.

## Version monitor / watchers

- Watch the RIGHT upstream repo (forks can lag or have extra tags).
- Repos with multiple image variants (nginx/apache/alpine) and commit-hash tags
  create false positives — pin the variant and a semver filter.
- Don't announce a version the cluster already runs (compare rendered/current
  image, not `helm list` chart string).
- Watchlist edits: edit the structured source of the ConfigMap, not a blind sed
  into an array; verify indentation.
- Remember: no audit log by default — distinguish an intentional `scale` from
  an apply by checking managedFields/replicas history.
