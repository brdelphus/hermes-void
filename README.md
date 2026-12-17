# hermes-void

Helm chart + image recipe to run **Hermes Agent on Void Linux** (multi-arch:
`amd64` and `arm64`) on Kubernetes.

There is no official multi-arch Void image on Docker Hub (`voidlinux/voidlinux`
is amd64 only), so the image is built from the official Void ROOTFS tarballs
(`void-x86_64-ROOTFS-*.tar.xz` / `void-aarch64-ROOTFS-*.tar.xz`), repacked
without `/proc`, `/sys`, `/dev` and `/run`, and unpacked into a `scratch` image.
The runtime is a real Void system with `xbps` available.

What the chart gives you:

- Hermes installed as a **git checkout on a PVC** (`/opt/data/hermes`), seeded
  from the image — so `hermes update` works inside the pod and upgrades are a
  `image.tag` bump.
- An **operator toolbox baked into the image**: kubectl, helm, terraform,
  packer, kustomize, doctl, k9s, awscli v2, azure-cli, oci-cli, jq, yq,
  ripgrep, fd, bat, delta, httpie, sops, age, gnupg, restic, skopeo, sqlite,
  git, ssh, tmux, strace, tcpdump, Python 3.12/3.14, ...
- **Three retained PVCs**: data (sessions, state, memories, git checkout),
  config (writable `config.yaml` + `SOUL.md` per profile) and skills (one
  subdirectory per profile).
- **ConfigMaps as seeds** for `config.yaml` / `SOUL.md`; the files themselves
  live on the config volume because Hermes rewrites its own config (schema
  migrations, `hermes config set`, the multiplex flag) — a read-only mount
  breaks it.
- **Multi-profile**: a `profiles` map; `default` plus any number of named
  profiles multiplexed by one gateway process, each with its own `.env`
  credentials and its own skills directory.
- **No secrets in the chart**: credentials come from Secrets you create.

## Layout

    image/Dockerfile            Void ROOTFS + operator toolbox + git checkout of Hermes
    image/entrypoint.sh         exec tini -g hermes <args>, HERMES_HOME=/opt/data
    chart/                      the hermes-void Helm chart
    values.example.yaml         documented, generic values (copy to values.local.yaml)
    scripts/build-local.sh      build + push the image for amd64 and arm64 (manifest list)
    scripts/register-binfmt.sh  register qemu-aarch64-static for cross-arch builds
    scripts/prepare-rootfs.sh   fetch + repack a Void ROOTFS (ARCH=arm64|amd64)
    scripts/hermes-remote       local `hermes chat` against the in-cluster gateway
    .github/workflows/image.yml build both arches on GitHub and push to GHCR

## How the install is laid out

    ConfigMap  <fullname>-config-seed[-<profile>]   seed for config.yaml / SOUL.md,
              mounted READ-ONLY at /seed/<profile> in the initContainer only
    Secret     <existing secret>                    default profile env (envFrom)
              <fullname>-env-<profile>              <profile>/.env (chart-managed,
                                                    only when profiles.<name>.env is set)
    PVC        <fullname>-data   (retain)           /opt/data: git checkout, state.db,
                                                    sessions, memories, logs, auth
    PVC        <fullname>-config (retain)           /opt/data/config.yaml (subPath
                                                    <profile>/config.yaml), SOUL.md
    PVC        <fullname>-skills (retain)           /opt/data/skills (default)
                                                    /opt/data/profiles/<name>/skills
    initContainer prepare                           layout, config/skills seed + migration,
                                                    git checkout seed/reconcile

- **Config is writable and lives on its own PVC** (`configPersistence`). The
  ConfigMap is only a seed: the init container copies it when the profile has no
  config yet, or when `profiles.<name>.reseed: true` (one-shot: apply, then set
  it back to false). An existing `/opt/data/config.yaml` from an older layout is
  migrated into the config volume before the seed is considered.
- **Hermes is a git install on the data volume** (`/opt/data/hermes/src` +
  `.venv`). The image carries a seed at `/opt/hermes/seed` (the repo cloned from
  git, with `.git` kept, so Hermes reports `Install method: git`); the init
  container copies it onto an empty volume and reconciles an existing checkout
  to the image's commit when `hermes.syncFromImage` is true. Upgrades:
  - bump `image.tag` + `helm upgrade` (deterministic: image = version), or
  - `hermes update` inside the pod (pulls upstream and re-syncs the venv on the
    volume), then set `hermes.syncFromImage: false` so the next image bump does
    not overwrite that.
- **Skills have their own PVC**, one subdirectory per profile. On the first
  start after the split, an empty `/skills/<profile>` inherits the skills from
  the old location on the data volume.
- **All PVCs are retained**: `helm.sh/resource-policy: keep` plus a StorageClass
  whose PVs are `Retain` (the default `Delete` policy drops the PV, and the data
  with it, when the PVC is deleted).
- **Multi-profile**: `profiles` is a map. `default` is the root profile; every
  other key becomes `/opt/data/profiles/<name>` and the gateway multiplexes them
  in one process (`gateway.multiplex_profiles: true`). Named profiles read
  credentials from their own `.env` — set `existingSecret` (a Secret with a
  `.env` key) or inline `env` (test only). They do **not** see the pod's
  process environment.

## Build the image

Locally, with podman:

    export IMAGE=ghcr.io/you/hermes-void
    ./scripts/register-binfmt.sh          # once per boot, needs root (cross-arch only)
    ./scripts/build-local.sh v1.0.6-void2 # builds amd64 + arm64, pushes a manifest list

`ARCHES="amd64"` restricts the build to one platform; `PUSH=0` builds without
pushing. Each arch is pushed as `<IMAGE>:<tag>-<arch>` and then referenced by
the manifest list `<IMAGE>:<tag>`, so `image.tag: v1.0.6-void2` works on both
architectures.

On GitHub (`.github/workflows/image.yml`): pushing a `v*` tag builds
`linux/amd64,linux/arm64` with buildx and pushes to `ghcr.io/<owner>/<repo>`
using the workflow's own `GITHUB_TOKEN`. No registry credentials to store.

The host arch builds natively; a foreign arch runs under `binfmt_misc` +
`qemu-*-static`. Expect 30-45 min for a cold arm64 build on an x86_64 host; the
layer cache keeps later builds to what changed.

Two constraints that bite during the build:

- The ROOTFS in `live/current` is an old snapshot while the repos are current,
  so **`xbps-install -Syu` (full upgrade) must run before installing anything** —
  updating only `xbps` aborts with `liblastlog2 … breaks util-linux`.
- `hermes-agent` refuses to build a wheel or sdist on purpose (`setup.py` guard:
  *"Building wheels or sdists for hermes-agent is not supported"*). The venv is
  an **editable** install linked to the source tree, so the source tree must
  stay at the same path (`/opt/data/hermes/src`) the venv points at.

### Why podman/buildx and not kaniko

kaniko does **not** chroot into the image it builds: every `RUN` runs with the
builder's own loader, so the Void binaries unpacked from the ROOTFS die against
the builder's glibc (`xbps-install: version 'GLIBC_2.38' not found`). podman and
buildx both execute each `RUN` inside the rootfs under emulation.

## Operator toolbox inside the image

Void packages: `terraform`, `packer`, `kubectl`, `helm`, `kustomize`, `doctl`,
`k9s`, `jq`, `yq`, `ripgrep`, `fd`, `fzf`, `bat`, `delta`, `jless`, `httpie`,
`sops`, `age`, `gnupg`, `restic`, `skopeo`, `sqlite`, `git`, `openssh`, `rsync`,
`tmux`, `strace`, `tcpdump`, `iproute2`, `bind-utils`, `whois`, `mtr`, `iperf3`,
`htop`, `ncdu`, `dust`, `parallel`, `uv`, `python3`...

Upstream binaries Void does not package, all version-pinned and sha256-verified
per architecture: `kubectl`, `helm`, `terraform`, `packer` (same versions Void
ships, so the image matches the distro), `awscli` v2 (official installer), and
`azure-cli` / `oci-cli` in their own venvs on a uv-managed Python 3.12 (the
system Python is 3.14 and azure-cli does not support it).

The X11 client libraries are in the image on purpose: some agent tools (a
headless browser driver) refuse to start without `libX11.so.6`.

## Install

    kubectl create namespace hermes-agent

    # Credentials: never in git. The API server platform only enables itself
    # when API_SERVER_KEY (>=16 chars) is in the pod environment.
    kubectl -n hermes-agent create secret generic hermes-void-env \
        --from-literal=API_SERVER_KEY="$(head -c32 /dev/urandom | xxd -p -c64)" \
        --from-literal=DEEPSEEK_API_KEY=...

    # Private registry only:
    kubectl -n hermes-agent create secret docker-registry regcred \
        --docker-server=ghcr.io --docker-username=... --docker-password=...

    cp values.example.yaml values.local.yaml   # then edit
    helm install hermes ./chart -n hermes-agent -f values.local.yaml
    # upgrade:
    helm upgrade hermes ./chart -n hermes-agent -f values.local.yaml --wait
    # helm 4 needs --server-side=false when the release object is large:
    helm upgrade hermes ./chart -n hermes-agent -f values.local.yaml --server-side=false --wait

Named profile credentials (one Secret per profile, `.env` key):

    kubectl -n hermes-agent create secret generic hermes-coder-env \
      --from-file=.env=/path/to/coder.env

## Reach it from another host

The gateway serves the OpenAI-compatible `api_server` platform on port 8642.
Do not expose it publicly; port-forward it:

    kubectl -n hermes-agent port-forward svc/hermes-hermes-void 8642:8642
    hermes peer add hermes --url http://127.0.0.1:8642 --key "$API_SERVER_KEY"

`scripts/hermes-remote` wraps that (port-forward + `hermes chat --base-url`)
for interactive or one-shot use against the in-cluster gateway.

Telegram needs its **own** bot token: reusing the token of a bot that another
gateway already polls makes both fight over `getUpdates`.

## Notes on the Void base

- `python3` on Void is 3.14; `pyproject.toml` allows `>=3.11,<3.15`.
- `base-devel` + the `-devel` headers stay in the image: a few pinned
  dependencies still compile from source on arm64.
- The gateway runs as PID 1 via `exec tini -g`; Kubernetes handles restarts and
  rollouts (no s6 supervision tree).
- `/opt/data/.env` overrides container environment variables inside Hermes. If a
  value "does not take effect", check that file on the volume first.
