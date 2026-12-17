# Storage and backups

## local-path semantics (k3s default)

- StorageClass `local-path` is a RWO, node-affine volume: the PV directory lives
  on one node under `/var/lib/rancher/k3s/storage/`. A pod using it cannot run on
  another node; if that node is down the pod is Pending until it returns.
- Default reclaim deletes the PV directory when the PVC is deleted. For data
  that must survive create a retain class:
  ```yaml
  apiVersion: storage.k8s.io/v1
  kind: StorageClass
  metadata:
    name: local-path-retain
    annotations: {storageclass.kubernetes.io/is-default-class: "false"}
  provisioner: rancher.io/local-path
  reclaimPolicy: Retain
  volumeBindingMode: WaitForFirstConsumer
  ```
- Never `rm -rf /var/lib/rancher/k3s` on a node: that directory holds the PVs.
- Pods sharing one RWO volume MUST be pinned to the same node (e.g. podAffinity,
  or same nodeSelector) — two replicas on different nodes will fight for it.

## PVCs and dump/sanitize

- `volumeName` in `spec` is immutable after creation. When snapshotting PVCs,
  keep `accessModes`, `storageClassName`, `volumeName`, `resources`; drop
  `status`/`uid`/`resourceVersion`/`managedFields`/`creationTimestamp`.
  Reapplying a manifest without `volumeName` can bind a different PV.
- Secret masking: put placeholder in `stringData`, not `data` (REPLACE_ME is not
  base64). For `kubernetes.io/dockerconfigjson` use valid JSON
  `{"auths":{}}`.
- Big CRDs/RBAC must be applied `--server-side --force-conflicts` (client-side
  apply stores the whole object in `last-applied-configuration` and hits the
  262144-byte annotation limit).
- Always dump per namespace with `metadata.namespace` present — a dump without
  namespace "disappears" from the namespace audit and applies into `default`.

## Backup strategy per app

- **Stateful DB**: logical dump (`pg_dump`, `mysqldump`) on a schedule plus
  volume snapshot copies; a volume copy of a running DB is not a backup.
  Test restore into a scratch namespace/container.
- **Files/volumes**: copy the PV directory or use restic to an off-box S3 target;
  include the app's `.env`/secret source of truth (encrypted).
- **Cluster config**: git repo of manifests/charts (values files, not secrets) +
  `helm get values -a` snapshots; etcd snapshots before upgrades.
- **Restore order**: namespace/secret → DB → volumes → app Deployment → ingress.
  Restore is not done until the real endpoint answers.
- Backups that never restored are unverified. Record the restore procedure
  alongside the backup job.

## Orphan cleanup (what is actually unused)

`Bound` does not mean in use. Check in this order:

1. PV in `Released`/`Available`: `kubectl get pv | grep -v Bound`.
2. PVC with no consumer: compare `claimName` of all pods with the PVC list.
3. Directories under `/var/lib/rancher/k3s/storage/` not referenced by any PV.
4. Old images/containers on nodes (`crictl images`, `crictl ps -a`) when disk
   pressure is the issue — with k3s, use `crictl`, not `docker`.

Before deleting a directory, prove it has no PV/claim; before deleting a PVC,
prove nothing mounts it. Dump manifests first.
