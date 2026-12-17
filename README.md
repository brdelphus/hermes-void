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
- **Web dashboard compiled into the image** and started with the gateway in the
  same container (`dashboard.enabled`), served with `--skip-build` — no node or
  pnpm at run time.
- **Ingress (networking.k8s.io/v1) or Gateway API HTTPRoute** for the API
  (8642) and/or the dashboard (9119), each on its own host.
- **No secrets in the chart**: credentials come from Secrets you create.

## Layout

    image/Dockerfile            Void ROOTFS + operator toolbox + git checkout of Hermes
                                + compiled web dashboard
    image/entrypoint.sh         seed safety net + exec tini -g hermes-run <args>
    image/hermes-run.sh         supervises the dashboard next to the main process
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
  `.venv`), and the dependencies are installed there too — by the `prepare`
  initContainer, once per empty volume:
  1. `git clone --depth 1 --branch bootstrap.ref bootstrap.repo` (the repo keeps
     its `.git`, so Hermes reports `Install method: git`),
  2. `uv sync --frozen --no-dev --link-mode=copy --extra ...` (`bootstrap.uvExtras`),
  3. `hermes pm install --tools-only`, then `--extra <name>` per
     `bootstrap.pmExtras` — the tool closure (ffmpeg, chromium, node, pnpm,
     python, ripgrep, cua-driver) and the isolated venvs Hermes manages itself,
  4. the dashboard SPA, built with the PM-managed node (a distro node is not
     accepted — the dashboard only trusts its own build),
  5. `uname -m` written next to each store as an architecture marker: a store
     built for another platform is rebuilt, never trusted.
  That needs **HTTPS egress from the pod** to the git host, PyPI and the npm
  registry, and takes minutes on a fresh volume; every later start finds the
  markers and skips it. A **baked image** (`BAKE_DEPS=true`) carries the finished
  checkout and stores at `/opt/hermes/seed*` and the init container just copies
  them — use it where pods have no egress. Upgrades:
  - bump `image.tag` + `helm upgrade` (deterministic: image = version), or
  - `hermes update` inside the pod (pulls upstream and re-syncs the venv on the
    volume), then set `hermes.syncFromImage: false` so the next image bump does
    not overwrite that (and with a slim image, bump `bootstrap.ref` instead).
- **Skills have their own PVC**, one subdirectory per profile. On the first
  start after the split, an empty `/skills/<profile>` inherits the skills from
  the old location on the data volume.
- **All PVCs are retained**: `helm.sh/resource-policy: keep` plus a StorageClass
  whose PVs are `Retain` (the default `Delete` policy drops the PV, and the data
  with it, when the PVC is deleted).
- **Publishing the live config back to a ConfigMap** (`configPublish.enabled`).
  A ConfigMap mount is always read-only and Hermes rewrites its own
  `config.yaml`, so the chart can only seed it. With publishing on, a
  `config-publisher` sidecar watches the writable file, replaces every value the
  pod got from its Secret with a `${VAR}` reference (Hermes expands those on
  load) and writes the result to a ConfigMap the pod owns, named
  `<fullname>-config-live[-<profile>]` — never the Helm-rendered seed, so an
  upgrade cannot reset what the agent configured. It fails closed: a leaf whose
  name looks like a credential and still holds a literal aborts the publication
  and logs the key (`configPublish.allowLiteralKeys` allows non-secret
  placeholders). The sidecar gets `create`/`get`/`patch` on that one ConfigMap
  and nothing else; credentials stay in the Secret.

      helm upgrade hermes ./chart -n hermes-agent --reuse-values \
        --set configPublish.enabled=true
      kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
        hermes config set agent.max_turns 200
      kubectl -n hermes-agent get cm hermes-hermes-void-config-live -o yaml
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
    ./scripts/build-local.sh v1.0.6-void9 # builds amd64 + arm64, pushes a manifest list

`ARCHES="amd64"` restricts the build to one platform; `PUSH=0` builds without
pushing. Each arch is pushed as `<IMAGE>:<tag>-<arch>` and then referenced by
the manifest list `<IMAGE>:<tag>`, so `image.tag: v1.0.6-void9` works on both
architectures.

On GitHub (`.github/workflows/image.yml`): pushing a `v*` tag builds
`linux/amd64,linux/arm64` with buildx and pushes to `ghcr.io/<owner>/<repo>`
using the workflow's own `GITHUB_TOKEN`. No registry credentials to store.

The workflow can also be dispatched by hand with two build profiles:

    gh workflow run image.yml -f tag=v1.0.6-void9                  # slim runtime
    gh workflow run image.yml -f tag=v1.0.6-void9 -f bake=true     # -> <tag>-baked
    gh workflow run image.yml -f tag=v1.0.6-void9 -f toolbox=full  # -> <tag>-tools

- `BAKE_DEPS=false` (default, the plain tag) — Void + python3 + uv + git +
  kubectl/helm. The chart installs Hermes and its dependency stores on the
  volume. Small image, pods need egress.
- `BAKE_DEPS=true` (`-baked`) — checkout, PM stores and dashboard build are
  inside the image (~2 GB). No egress needed; every node pulls and stores it.
- `TOOLBOX=full` (`-tools`) — adds the cloud/IaC utility layers on top.

Measured on the published tags: the slim image is **478 MB compressed** (`amd64`,
456 MiB; `arm64` 446 MiB), against 1.93 GB for the baked one. Installing
Hermes on an empty data volume takes about **5 minutes** (clone + uv sync + PM
stores + dashboard build, ~2.6 GB on the volume); the next pod start does
nothing and is ready in ~20 s, because every store is stamped with `uname -m`
and the init container leaves a matching one alone.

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

## What is in the image

Always: the Void base with `python3`, `uv`, `base-devel` (a couple of locked
dependencies still compile on arm64), `git`, `curl`, `jq`, `yq`, `ripgrep`, `fd`,
`sqlite`, `tini`, the X11 client libraries (a headless browser driver refuses to
start without `libX11.so.6`) and upstream `kubectl` + `helm`, sha256-verified per
architecture.

With `TOOLBOX=full` only: `terraform`, `packer`, `kustomize`, `doctl`, `k9s`,
`sops`, `age`, `gnupg`, `restic`, `skopeo`, `fzf`, `bat`, `delta`, `jless`,
`httpie`, `vim`, `nano`, `tmux`, `tree`, `strace`, `tcpdump`, `netcat`, `socat`,
`iproute2`, `bind-utils`, `whois`, `mtr`, `iperf3`, `htop`, `ncdu`, `dust`,
`parallel`, `openssh`, `rsync`, `sudo`, plus the `awscli` v2 installer and
`azure-cli` / `oci-cli` in their own venvs on a uv-managed Python 3.12 (the
system Python is 3.14 and azure-cli does not support it).

Headless browsers, also version-pinned and sha256-verified per architecture —
neither is packaged by Void, and both are runtime tools the chart does not
install, so a slim image without them ships no browser at all:

- `lightpanda` — Zig browser: a cheap CDP server (`lightpanda serve`) and a fast
  single-page renderer (`lightpanda fetch --dump html|markdown|png`). Note that
  it only exposes the CDP root websocket — `/json/new` and `/json/list` answer
  with `[]`, so it is not a drop-in Chromium replacement.
- `obscura` + `obscura-worker` — Rust stealth headless, the one that walks
  through WAFs (`--stealth`).

Skills: the repo's `skills/` tree (`docker-ops`, `hermes-skill-audit`,
`k3s-ops`, `void-linux-ops`) is copied into the image at
`/opt/hermes/skills-seed`, and the chart's `prepare` init container installs it
into every profile's skills directory on each start (`bootstrap.installSkills`,
on by default). The image owns those skills, so they follow an image upgrade;
anything else in the skills directory is left alone.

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

## Web dashboard

The dashboard SPA is built into the image (node 26 + pnpm 12 are build-only and
deleted in the same layer) and lives at `hermes_cli/web_dist` in the checkout,
with `HERMES_WEB_DIST` pointing at it. `hermes-run.sh` starts
`hermes dashboard --host $HERMES_DASHBOARD_HOST --port $HERMES_DASHBOARD_PORT
--no-open --skip-build` next to the main Hermes process when `HERMES_DASHBOARD`
is truthy; the chart sets those variables when `dashboard.enabled: true`.

Auth is Hermes' fail-closed gate: a non-loopback bind (0.0.0.0 in a pod)
refuses to start without an auth provider. Put the credentials in the profile's
existing Secret (they become pod env, which the dashboard reads):

    kubectl -n hermes-agent create secret generic hermes-void-env \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD='...' \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(openssl rand -base64 32)" \
        --from-literal=API_SERVER_KEY="$(head -c32 /dev/urandom | xxd -p -c64)"

(or the OAuth variables for an internet-facing deploy — see the upstream
web-dashboard docs). Without a provider the dashboard logs the refusal and
exits; the gateway keeps serving.

Expose it with `ingress:` or `httpRoute:` in the values:

    dashboard:
      enabled: true
      port: 9119
    ingress:
      enabled: true
      className: traefik
      tls:
        - hosts: [hermes.example.com]
          secretName: hermes-tls
      api:
        enabled: true
        host: hermes-api.example.com
      dashboard:
        enabled: true
        host: hermes.example.com

`ingress.api`/`ingress.dashboard` each emit one rule pointing at the
`api-server` (8642) or `dashboard` (9119) port of the Service. For Gateway API
use `httpRoute.parentRefs` plus the same `api`/`dashboard` blocks with
`hostnames` and `pathPrefix` — one HTTPRoute per surface, both attached to the
same parentRefs.

## Backends the chart brings up

Three optional blocks, **all enabled by default** — a plain install comes up
with working web extraction and recall. Turn any of them off (`enabled: false`)
and the chart renders nothing for it; point the agent at a stack that already
exists in the namespace instead.

`firecrawl:` deploys the self-hosted Firecrawl stack: `api`
(`node dist/src/harness.js --start-docker`, port 3002), `playwright-service`,
`redis`, `rabbitmq` and a `nuq-postgres` StatefulSet with its own PVC. Every
object is release-prefixed and the endpoints are passed explicitly as env
(`REDIS_URL`, `NUQ_RABBITMQ_URL`, `PLAYWRIGHT_MICROSERVICE_URL`,
`POSTGRES_*`) — the upstream image defaults to Docker Compose DNS names
(`redis:6379`, `rabbitmq:5672`, …) which would collide between releases. The
Postgres password is generated on first install and read back from the release
Secret afterwards, so an upgrade never rotates it out from under the database.
The agent gets `FIRECRAWL_API_URL` and needs no key.

`hyMemory:` runs the Hy-Memory recall service as a **sidecar** of the gateway
pod, bound to 127.0.0.1 — the API has no authentication, so it must not sit on
the cluster network. The `prepare` init container puts the `hy_memory` plugin in
each profile's `plugins/` directory (three files fetched from the fork at a
pinned commit) and sets `memory.provider: hy_memory` in the profile config, so
the provider is wired before the gateway starts. The venv is provisioned once
on the data volume (`/opt/data/.venvs/hy-memory`), which keeps the image small.

`ollama:` is the embedder hyMemory talks to (`/v1`, OpenAI-compatible). The
model is pulled by a second container in the same pod on first start. Set
`hyMemory.embedder.baseUrl` to an Ollama that already exists and turn this off.

    hyMemory:
      userId: rodrigo
      agentId: valeria
      embedder:
        model: bge-m3      # keep in sync with ollama.model
        dims: 1024         # the collection is sized on first write

## How the Service is exposed

The chart default is `service.type: ClusterIP`: the API (8642) and the
dashboard (9119) are reachable only inside the cluster. `LoadBalancer` and
`NodePort` are opt-in — on k3s `LoadBalancer` is answered by the built-in
servicelb (klipper), which is also what a k3d port mapping targets. Use
`ingress:` (see above) when you want HTTP routing rather than a raw load
balancer, or `kubectl port-forward` for an occasional session.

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
