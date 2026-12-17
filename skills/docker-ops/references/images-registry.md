# Images: build, inspect, registry

## Inspecting an image without pulling (registry API)

Useful when Docker isn't available (CI, k3s node) or to check arch/tags fast.

```python
import json, urllib.request, urllib.error
ACCEPT = ",".join([
  "application/vnd.oci.image.index.v1+json",
  "application/vnd.docker.distribution.manifest.list.v2+json",
  "application/vnd.oci.image.manifest.v1+json",
  "application/vnd.docker.distribution.manifest.v2+json"])

def get(host, path, token=None):
    h = {"Accept": ACCEPT}
    if token: h["Authorization"] = "Bearer " + token
    req = urllib.request.Request(f"https://{host}{path}", headers=h)
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        return f"HTTP {e.code} {e.read()[:200]!r}"   # 404 = tag absent, not broken
```

- **Tokens**: Docker Hub `https://auth.docker.io/token?service=registry.docker.io&scope=repository:<repo>:pull`;
  GHCR `https://ghcr.io/token?scope=repository:<org>/<repo>:pull`; `quay.io`
  and `registry.k8s.io` anonymous.
- **Two hops**: tag → OCI index (`manifests[]` with `platform.architecture`)
  → pick arch manifest → `config.digest` → config blob has Entrypoint/Cmd/Env/WorkingDir.
  Single-arch image has NO `manifests` key; `architecture` is at the root —
  `"manifests" not in d` is single-arch, not "no arch".
- **Tag with `+` doesn't exist on Docker Hub**: `v1.2.3+k3s1` becomes
  `v1.2.3-k3s1`. Query the actual published tag.
- **Check arch before recommending a host**: the index lists `linux/amd64`,
  `linux/arm64`, etc. A 404 on a variant suffix (`-distroless`) may just mean
  that variant didn't exist in that release — probe the base tag.
- **Official image may only exist on GHCR**: a 404 on Docker Hub means "not in
  that registry", not "no image" — retry the same path on GHCR.
- **Extract a file from layers**: download layers from the arch manifest,
  `tar -xzf` each (gzip). Small scripts/entrypoints live in a small layer
  (check `layers[].size`).
- **Prove what runs = what was published**: compare the pod/container image
  digest (`docker inspect` / kubelet imageID) with the registry digest.

## Build

```sh
docker build -f docker/Dockerfile -t <img>:<tag> .
docker build --target builder -t <img>-builder:test -f <dockerfile> .   # inspect stage
docker run --rm <img>-builder:test sh -c '...'
```

- `.dockerignore` matters: build context includes everything (`COPY . .`).
- Order layers: dependency manifests + install first, source last.
- Multi-stage builds: keep runtime stage minimal.
- Build args are not secrets (visible in history/image). Secrets belong to
  BuildKit `--secret` or runtime env, never `ARG`.
- Do not `apt/xbps upgrade` in the image to "update"; rebuild from a new base to
  keep builds reproducible.

## Multi-arch with buildx

```sh
docker buildx create --name <builder> --driver docker-container \
  --platform linux/amd64,linux/arm64 --use
docker buildx build --builder <builder> --platform linux/amd64,linux/arm64 \
  -t <img>:<tag> --push -f <dockerfile> .
```

- The `docker-container` driver is required for multi-arch (the `docker` driver
  can only build the host platform and cannot push an index).
- Foreign arch runs under QEMU emulation — very slow for heavy compiles (30-60
  min). Run detached with a log, and consider native arm builders (a buildkit
  pod on ARM nodes) when this becomes the bottleneck.
- Split arch jobs (`--platform linux/amd64` → tag `:amd64`, `linux/arm64` →
  `:arm64`) then merge with imagetools; each arch tag is pushed as soon as it
  finishes, so you can test on its platform before the merge completes:
  ```sh
  docker buildx imagetools create <img>:latest <img>@sha256:<d1> <img>@sha256:<d2>
  ```
- `docker buildx imagetools inspect <img>:<tag>` shows digest and platforms;
  `create -t <img>:latest <img>:<version>` re-tags without rebuilding.
- Run builds with `--provenance=false --sbom=false` when a registry in the path
  rejects attested manifests.

## GHCR and push gotchas

- Login: `echo "<token>" | docker login ghcr.io -u <user> --password-stdin` (no
  password in argv/history). Isolate with `sg docker -c '...'`.
- **User-scoped packages pushed with a PAT are private and have no in-place
  visibility switch.** The user package REST API has only GET/DELETE/versions;
  `PUT /user/packages/container/{name}` visibility doesn't exist for user
  packages. A repo's `GITHUB_TOKEN` cannot push to an existing user-scoped
  package (denied). Path to a public, repo-linked package: delete the
  user-scoped package and publish via GitHub Actions with `GITHUB_TOKEN` — the
  push creates a package linked to the repo and inherits its visibility.
- Multi-arch CI: one job per arch (`setup-qemu` for emulated arm64), push
  `:amd64`/`:arm64`, then a merge job with `imagetools create` for `:latest`.
- `:latest` stays on the old image until the merge job finishes — check the run
  status; for a fast test point at the per-arch tag that already finished.
- Docker Hub `+` in tag is invalid (see above), and private pulls need
  `docker login` on the host or an `imagePullSecret` in Kubernetes.
- Rate limits on anonymous Docker Hub pulls — authenticate for CI/fleet work.
