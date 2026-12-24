> A Hermes agent that **actually works**, on Kubernetes or Docker: one
> `helm install` (or `docker compose up`) gives you the agent, its backends and
> a way in for your mobile or desktop.

# hermes-void

Helm chart + image recipe to run **Hermes Agent on Void Linux** (multi-arch:
`amd64` and `arm64`) on Kubernetes.

There is no official multi-arch Void image on Docker Hub (`voidlinux/voidlinux`
is amd64 only), so the image is built from the official Void ROOTFS tarballs
(`void-x86_64-ROOTFS-*.tar.xz` / `void-aarch64-ROOTFS-*.tar.xz`), repacked
without `/proc`, `/sys`, `/dev` and `/run`, and unpacked into a `scratch` image.
The runtime is a real Void system with `xbps` available.

What the chart gives you:

- Hermes installed as a **git checkout on a PVC** (`/opt/data/hermes`), cloned
  by the init container or seeded from a baked image — so `hermes update` works
  inside the pod and upgrades are an `image.tag` bump.
- **Working web extraction and recall out of the box**: a self-hosted
  **Firecrawl** stack, **Hy-Memory** as a sidecar and the **Ollama** that embeds
  for it. All three are optional and all three default to `enabled: true`; see
  [Backends the chart brings up](#backends-the-chart-brings-up).
- **Skills shipped with the image** (`skills/` in this repo) installed into
  every profile's skills directory by the init container, so an install starts
  with them instead of fetching anything.
- **Headless browsers in the image**: `lightpanda` (cheap CDP server, fast
  single-page renderer) and `obscura` (stealth, for WAF-protected pages).
- **Three retained PVCs** for Hermes — data (sessions, state, memories, git
  checkout), config (writable `config.yaml` + `SOUL.md` per profile) and skills
  (one subdirectory per profile) — plus one per bundled backend that needs disk.
- **ConfigMaps as seeds** for `config.yaml` / `SOUL.md`; the files themselves
  live on the config volume because Hermes rewrites its own config (schema
  migrations, `hermes config set`, the multiplex flag) — a read-only mount
  breaks it.
- **Multi-profile**: a `profiles` map; `default` plus any number of named
  profiles multiplexed by one gateway process, each with its own `.env`
  credentials and its own skills directory.
- **Webapp compiled into the image** and served by the gateway's own HTTP
  listener (`webapp.enabled`) — the browser workspace upstream points at since
  `hermes dashboard` is deprecated upstream. No node or pnpm at run time.
- **Exposure on your terms**: `service.type` is `ClusterIP` by default;
  `LoadBalancer`/`NodePort` are opt-in, and **Ingress (networking.k8s.io/v1) or
  Gateway API HTTPRoute** can route the API (8642) and the Webapp (9120)
  separately.
- **No secrets in the chart**: credentials come from Secrets you create.
- **From a phone**: a Telegram bot the gateway polls, the Webapp in a mobile
  browser, or the official Hermes Mobile app attaching to this install — see
  [Telegram](#telegram) and [Use it from a phone](#use-it-from-a-phone).
- **Or no Kubernetes at all**: `docker/` is a Compose stack with the same image
  and the same layout — see [docker/README.md](docker/README.md).

## Layout

    image/Dockerfile            Void ROOTFS + runtime (+ headless browsers, + the
                                skills seed); with BAKE_DEPS the Hermes checkout,
                                its dependency stores and the Webapp bundle too
    image/entrypoint.sh         seed safety net + exec tini -g hermes-run <args>
    image/hermes-run.sh         execs the main process and forwards signals
    skills/                     skills built into the image and installed per profile
    chart/                      the hermes-void Helm chart
    docker/                     Docker Compose stack with the same layout (no k8s)
    values.example.yaml         documented, generic values (copy to values.local.yaml)
    skill-audit.md              what installed skills cost and how to audit / disable them
    upgrade.md                  upgrade path: Hermes, the image, chart pins, every backend
    scripts/build-local.sh      build + push the image for amd64 and arm64 (manifest list)
    scripts/register-binfmt.sh  register qemu-aarch64-static for cross-arch builds
    scripts/prepare-rootfs.sh   fetch + repack a Void ROOTFS (ARCH=arm64|amd64)
    scripts/hermes-remote       local `hermes chat` against the in-cluster gateway
    .github/workflows/image.yml build both arches on GitHub and push to GHCR

## How the install is laid out

    ConfigMap  <fullname>-config-seed[-<profile>]   seed for config.yaml / SOUL.md,
              mounted READ-ONLY at /seed/<profile> in the initContainer only
    Secret     <existing secret>                    default profile env (envFrom)
              <fullname>-env                        when values.secrets is set
              <fullname>-env-<profile>              <profile>/.env (only when
                                                    profiles.<name>.env is set)
    PVC        <fullname>-data   (retain)           /opt/data: git checkout, state.db,
                                                    sessions, memories, logs, auth
    PVC        <fullname>-config (retain)           /opt/data/config.yaml (subPath
                                                    <profile>/config.yaml), SOUL.md
    PVC        <fullname>-skills (retain)           /skills/<profile> in the
                                                    initContainer, mounted at
                                                    <profile home>/skills in the pod
    initContainer prepare                           layout, config/skills seed +
                                                    migration, git checkout seed,
                                                    plugin + memory provider, skills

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
  4. the Webapp renderer, built with the PM-managed node (a distro node is not
     accepted — the bundle is only trusted when its own PM node built it),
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
  the old location on the data volume. The skills the image ships
  (`/opt/hermes/skills-seed`, the repo's `skills/` tree) are copied over it on
  **every** start (`bootstrap.installSkills`): the image owns those names, so
  they follow an image upgrade, and everything else in the directory is left
  alone.
- **All PVCs are retained**: `helm.sh/resource-policy: keep` plus a StorageClass
  whose PVs are `Retain` (the default `Delete` policy drops the PV, and the data
  with it, when the PVC is deleted). The bundled backends' volumes
  (`<fullname>-ollama-data`, the Firecrawl Postgres) use `persistence.keep` and
  `firecrawl.postgres.storageClass` / `ollama.storageClass` the same way.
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

The workflow can also be dispatched by hand, picking a build profile:

    gh workflow run image.yml -f tag=v1.0.6-void9                  # slim runtime
    gh workflow run image.yml -f tag=v1.0.6-void9 -f bake=true     # -> <tag>-baked
    gh workflow run image.yml -f tag=v1.0.6-void9 -f toolbox=full  # -> <tag>-tools

- `BAKE_DEPS=false` (default, the plain tag) — Void + python3 + uv + git +
  kubectl/helm + the headless browsers + the skills seed. The chart installs
  Hermes and its dependency stores on the volume. Small image, pods need egress.
- `BAKE_DEPS=true` (`-baked`) — checkout, PM stores and Webapp build are
  inside the image (~2 GB). No egress needed; every node pulls and stores it.
- `TOOLBOX=full` (`-tools`) — adds the cloud/IaC utility layers on top.

Measured on the published tags: the slim image is **478 MB compressed** (`amd64`,
456 MiB; `arm64` 446 MiB), against 1.93 GB for the baked one. Installing
Hermes on an empty data volume takes about **5 minutes** (clone + uv sync + PM
stores + Webapp build, ~2.6 GB on the volume); the next pod start does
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

Headless browsers, version-pinned and sha256-verified per architecture — neither
is packaged by Void, and both are runtime tools the chart does not install, so a
slim image without them ships no browser at all:

- `lightpanda` — Zig browser: a cheap CDP server (`lightpanda serve`) and a fast
  single-page renderer (`lightpanda fetch --dump html|markdown|png`). Note that
  it only exposes the CDP root websocket — `/json/new` and `/json/list` answer
  with `[]`, so it is not a drop-in Chromium replacement.
- `obscura` + `obscura-worker` — Rust stealth headless, the one that walks
  through WAFs (`--stealth`).

Both answer as **plain MCP servers** (`lightpanda mcp`, `obscura mcp --slim
--stealth`) and the chart seeds them under `mcp_servers:`, so the agent gets
them as real tools without a CDP endpoint to babysit — see
[Browser tools over MCP](#browser-tools-over-mcp). Hermes still has no obscura
support of its own, and `browser.engine` stays `auto` (Chromium) for the
built-in browser toolset. The CLI surface, the CDP entry points and the rest of
the image inventory are also documented in the bundled `image-toolbox` skill.

Skills: the repo's `skills/` tree (`docker-ops`, `hermes-skill-audit`,
`image-toolbox`, `k3s-ops`, `void-linux-ops`) is copied into the image at
`/opt/hermes/skills-seed` and installed into every profile by the init
container (see [How the install is laid out](#how-the-install-is-laid-out)). It
is present in every build profile — the slim image included.

## Backends the chart brings up

Three optional blocks, **all enabled by default** — a plain install comes up
with working web extraction and recall. Turn any of them off (`enabled: false`)
and the chart renders nothing for it; point the agent at a stack that already
exists in the namespace instead.

Every image the chart runs is pinned to a version (`firecrawl:2.11.974` and the
matching `sha-…` playwright/postgres builds, `ollama/ollama:0.40.23`) — nothing
follows `:latest`, so an upgrade is always a deliberate edit.

`firecrawl:` deploys the self-hosted Firecrawl stack: `api`
(`node dist/src/harness.js --start-docker`, port 3002), `playwright-service`,
`redis`, `rabbitmq` and a `nuq-postgres` StatefulSet with its own PVC. Every
object is release-prefixed and the endpoints are passed explicitly as env
(`REDIS_URL`, `NUQ_RABBITMQ_URL`, `PLAYWRIGHT_MICROSERVICE_URL`,
`POSTGRES_*`) — the upstream image defaults to Docker Compose DNS names
(`redis:6379`, `rabbitmq:5672`, …) which would collide between releases. The
Postgres password is generated on first install and read back from the release
Secret (`<fullname>-firecrawl-secrets`) afterwards, so an upgrade never rotates
it out from under the database. The agent gets `FIRECRAWL_API_URL` and needs no
key. Tune it with `firecrawl.postgres.{size,storageClass}` and the per-component
`resources`.

`hyMemory:` runs the Hy-Memory recall service as a **sidecar** of the gateway
pod, bound to 127.0.0.1 — the API has no authentication, so it must not sit on
the cluster network. The `prepare` init container puts the `hy_memory` plugin in
each profile's `plugins/` directory (three files fetched from the fork at a
pinned commit, `hyMemory.plugin.{repo,ref,path}`) and sets
`memory.provider: hy_memory` in the profile config, so the provider is wired
before the gateway starts. The venv is provisioned once on the data volume
(`/opt/data/.venvs/hy-memory`), which keeps the image small. Its LLM key is
read from the pod environment variable named by `hyMemory.llm.apiKeyEnv`
(`DEEPSEEK_API_KEY` by default) — the same Secret the agent uses.

`ollama:` is the embedder hyMemory talks to (`/v1`, OpenAI-compatible). The
model is pulled by a second container in the same pod on first start, so nothing
has to be pulled by hand. Set `hyMemory.embedder.baseUrl` to an Ollama that
already exists and turn this off.

    hyMemory:
      userId: default       # identity memories are filed under
      agentId: hermes
      embedder:
        model: bge-m3       # keep in sync with ollama.model
        dims: 1024          # the collection is sized on first write

The dims must match the model: the vector collection is created with that width
and a mismatch makes every write fail.

## Install

    kubectl create namespace hermes-agent

    # Credentials: never in git. The API server platform only enables itself
    # when API_SERVER_KEY (>=16 chars) is in the pod environment; the Hy-Memory
    # sidecar reads DEEPSEEK_API_KEY (hyMemory.llm.apiKeyEnv) from the same
    # Secret.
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

Charts 0.6.5 and newer select the agent workload with
`app.kubernetes.io/component: agent` (before that, name + instance matched
every pod of the release, so `kubectl port-forward svc/...` and
`kubectl logs deploy/...` could land on a firecrawl pod). A Deployment's
`spec.selector` is immutable, so coming from 0.6.4 or earlier delete the
Deployment once and let the upgrade recreate it — the data lives on the PVCs:

    kubectl -n hermes-agent delete deploy hermes-hermes-void
    helm upgrade hermes ./chart -n hermes-agent -f values.local.yaml --wait

A first install takes a few minutes: `prepare` installs Hermes on the volume,
the Hy-Memory sidecar builds its venv, Ollama pulls the embedding model and the
Firecrawl pods start in parallel. The gateway pod counts as ready when `prepare`
and the Hy-Memory readiness probe (its own `/healthz` on loopback) both pass.

Named profile credentials (one Secret per profile, `.env` key):

    kubectl -n hermes-agent create secret generic hermes-coder-env \
      --from-file=.env=/path/to/coder.env

## Webapp

The browser workspace is the gateway's **Webapp**, not the standalone
`hermes dashboard`: upstream deprecated the dashboard ("replaced by the gateway
Webapp and Hermes Desktop") and `hermes serve` with it. There is no second
process to babysit — `gateway run` binds one HTTP listener to `webapp.port`
(9120) and mounts the renderer bundle named by `HERMES_WEBAPP_DIST`.

The bundle is built into the image (node 26 + pnpm 12 are build-only and deleted
in the same layer) and lives at `apps/desktop/dist-webapp` in the checkout;
`hermes-void.webappDist` points `HERMES_WEBAPP_DIST` there. A slim image builds
it once in the `prepare` initContainer (`bootstrap.buildWebapp`).

`webapp.enabled`, `webapp.host`, `webapp.port` and `webapp.public_url` are
*config*, not env: the gateway reads them from its own home's `config.yaml` (the
`default` profile), so the prepare initContainer writes them with
`hermes config set` on every start — change the values file and the next upgrade
carries it, no reseed. `publicUrl` is the origin the browser opens; behind a TLS
proxy it is what the Host/Origin guard trusts and what the sign-in callback uses.

Auth is Hermes' fail-closed gate: a non-loopback host or a `publicUrl` refuses
to serve the Webapp without an auth provider. Put the credentials in the
profile's existing Secret (they become pod env, which the gateway reads):

    kubectl -n hermes-agent create secret generic hermes-void-env \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD='...' \
        --from-literal=HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(openssl rand -base64 32)" \
        --from-literal=API_SERVER_KEY="$(head -c32 /dev/urandom | xxd -p -c64)"

(or the OAuth variables for an internet-facing deploy — see the upstream
Webapp auth docs). Without a provider the gateway logs the refusal and keeps
serving everything else; the Webapp listener stays off.

## How the Service is exposed

The chart default is `service.type: ClusterIP`: the API (8642) and the
Webapp (9120) are reachable only inside the cluster. `LoadBalancer` and
`NodePort` are opt-in — on k3s `LoadBalancer` is answered by the built-in
servicelb (klipper), which is also what a k3d port mapping targets. Use
`ingress:` when you want HTTP routing rather than a raw load balancer, or
`kubectl port-forward` for an occasional session.

    webapp:
      enabled: true
      port: 9120
      publicUrl: https://hermes.example.com
    ingress:
      enabled: true
      className: traefik
      tls:
        - hosts: [hermes.example.com, hermes-api.example.com]
          secretName: hermes-tls
      api:
        enabled: true
        host: hermes-api.example.com
      webapp:
        enabled: true
        host: hermes.example.com

`ingress.api`/`ingress.webapp` each emit one rule pointing at the `api-server`
(8642) or `webapp` (9120) port of the Service; the API rule only renders when
`apiServer.enabled`, the Webapp rule only when `webapp.enabled`. Leave a `host`
empty for a catch-all rule (single rule only). For Gateway API use
`httpRoute.parentRefs` plus the same `api`/`webapp` blocks with `hostnames` and
`pathPrefix` — one HTTPRoute per surface, both attached to the same parentRefs.

## Reach it from another host

The gateway serves the OpenAI-compatible `api_server` platform on port 8642.
Do not expose it publicly; port-forward it:

    kubectl -n hermes-agent port-forward svc/hermes-hermes-void 8642:8642
    hermes peer add hermes --url http://127.0.0.1:8642 --key "$API_SERVER_KEY"

`scripts/hermes-remote` wraps that (port-forward + `hermes chat --base-url`)
for interactive or one-shot use against the in-cluster gateway.

## Browser tools over MCP

Hermes' own browser toolset drives Chromium. The image also ships two headless
browsers that speak MCP, and the chart connects both at gateway start — the
agent sees them as deferred tools (`mcp__lightpanda__*`, `mcp__obscura__*`),
found with `tool_search` and used through `tool_describe` / `tool_call`:

- `lightpanda` — cheap, text-first renderer: `goto`, `markdown`, `html`, `links`,
  `screenshot`, `extract`, `tree`, cookie and session tools.
- `obscura --slim --stealth` — the WAF walker: `browser_navigate`,
  `browser_snapshot`, `browser_markdown`, `browser_click` / `browser_fill`.

Seeded in `profiles.default.config`:

```yaml
mcp_servers:
  lightpanda:
    command: /usr/local/bin/lightpanda
    args: [mcp]
  obscura:
    command: /usr/local/bin/obscura
    args: [mcp, --slim, --stealth]
```

Two things make this work, and both are defaults:

- the `mcp` extra is installed **twice** — in the uv venv
  (`bootstrap.uvExtras`) and, more importantly, in the PM environment the
  gateway actually runs from (`bootstrap.pmExtras` → `hermes pm install --extra
  mcp`). An extra present only in `.venv` is invisible to the running agent:
  the session imports from `$HERMES_HOME/installs/<key>/…`, which is why
  `hermes mcp test` can succeed while a session reports *"the 'mcp' Python SDK
  is not installed"*. The prepare step reconciles `pmExtras` against
  `hermes pm status` on every start, so upgrading a release lands the extra on
  an existing volume. The same rule sends `firecrawl` (the SDK the default web
  backend imports) into `pmExtras`: without it every `web_extract` logs
  *"backend 'firecrawl' failed … not installed"* and limps along on the keyless
  fallback instead of using the SDK.
- the gateway connects the servers at start (`MCP tool discovery finished for
  profile 'default'`). A server that failed to connect is *parked* for the life
  of that process — after installing the SDK, restart the pod instead of waiting
  for a retry.

Check it:

```sh
hermes mcp list                 # the two servers, enabled
hermes mcp test lightpanda      # connects, lists the tools, exits 0
```

Turn one off with `enabled: false` under its `mcp_servers` entry, or drop the
block. Obscura blocks loopback/RFC1918 by default; add `--allow-private-network`
to its args to scrape a service inside the cluster.

## Telegram

The simplest way to use the agent from a phone: the gateway talks to Telegram
itself, so nothing has to reach into the cluster.

1. Create the bot: **@BotFather** → `/newbot` → pick a name and a `…bot`
   username. It answers with a token shaped
   `123456789:ABCdefGHIjklMNOpqrSTUvwxYZ`. Keep it private — anyone holding it
   controls the bot (`/revoke` in BotFather if it leaks).
2. Get your **numeric** user id (not the username): message **@userinfobot**.
   Hermes authorizes senders by id; without an allowlist it denies everybody.
3. Put both in the profile's Secret (the chart mounts `existingSecrets` as pod
   environment, so the pod has to be recreated for a new value):

       kubectl -n hermes-agent patch secret hermes-void-env --type merge -p \
         "$(kubectl -n hermes-agent create secret generic x --dry-run=client -o json \
              --from-literal=TELEGRAM_BOT_TOKEN='123456789:ABCd…' \
              --from-literal=TELEGRAM_ALLOWED_USERS='123456789' \
            | jq -c '{data}')"
       kubectl -n hermes-agent rollout restart deploy/hermes-hermes-void

   The `patch` is deliberate: `kubectl create secret … | kubectl apply -f -`
   replaces the whole `data` map and would drop the other keys.
4. Watch the log for `Connected to Telegram (polling mode)`; then send the bot a
   message. `hermes gateway setup` inside the pod does the same interactively,
   and the Webapp's **Messaging → Telegram → Create with QR** does it from
   your phone: it creates the bot, reads your user id, writes
   `TELEGRAM_BOT_TOKEN` / `TELEGRAM_ALLOWED_USERS` into the profile `.env` on the
   volume and restarts the gateway.

Groups need two more things: **@BotFather → `/setprivacy` → Disable** (a bot in
privacy mode only sees commands and replies), and the group's chat id in
`TELEGRAM_GROUP_ALLOWED_CHATS`. The seed config already sets
`telegram.require_mention: true` (the bot stays quiet unless mentioned) and
`typing_indicator: true`; `TELEGRAM_HOME_CHANNEL` is where cron results are
delivered.

Telegram needs its **own** bot token: reusing the token of a bot that another
gateway already polls makes both fight over `getUpdates` (409 Conflict, and
messages land in whichever one wins).

## Use it from a phone

Three surfaces, from least to most work:

- **Telegram** (above) — no client to install, no exposure. This is the one to
  start with.
- **A browser** — the Webapp is a normal web app. Enable it with
  `webapp.enabled: true` behind an ingress (`ingress.webapp`) or a port-forward,
  open it on the phone and sign in. Do not
  `kubectl -n hermes-agent port-forward svc/hermes-hermes-void 9120:9120` from a
  laptop and expect the phone to reach it: forward to `0.0.0.0` only if you
  really want the whole network on it, and remember the Webapp is a shell as the
  pod's user.
- **Hermes Mobile** — the official iOS/Android app
  ([App Store](https://apps.apple.com/us/app/hermes-agent-by-nous-research/id6807440627),
  [Google Play](https://play.google.com/store/apps/details?id=ai.nousresearch.hermes.mobile)).
  It works with a Nous-hosted agent, and it also connects to a Hermes **you**
  run — over home Wi-Fi, Tailscale, HTTPS or SSH. Chats it starts show up in this
  install's Webapp under the `mobile` label, so the app is talking to the Webapp
  listener, which means the Webapp has to exist, be reachable from the phone and
  have a login:

  1. `webapp.enabled: true` (the gateway then binds `0.0.0.0:9120`).
  2. Credentials in the Secret — `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`,
     `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD`, `HERMES_DASHBOARD_BASIC_AUTH_SECRET`
     (32+ random bytes; without it a new signing key is minted per boot and
     every login is lost at each restart). That is the login the app and the
     Webapp both use.
  3. Reachability: a Tailscale/LAN address, an SSH tunnel, or `ingress.webapp`
     with TLS. Behind an ingress the pod binds `0.0.0.0` and `webapp.publicUrl`
     names the origin the browser opens — the Host/Origin guard trusts it and
     the sign-in callback is registered against it.
  4. Check the gate before blaming the app:

         curl -s https://hermes.example.com/api/status | jq '.auth_required, .auth_providers'
         # true
         # ["basic"]

  5. In the app, add the machine with that URL and sign in with the same
     credentials.

  Then add it to **Hermes Desktop** the same way (Settings → Gateways → Remote
  gateway, remote URL + sign-in) if you want the desktop app on your laptop
  driving this cluster.

**Do not put the password provider on the public internet.** Basic auth is a
single shared credential with no MFA and no per-user accounts: use it on a
LAN/VPN, or switch to the Nous Portal OAuth / a self-hosted OIDC provider for a
Webapp exposed to the internet. Whoever is signed in can run commands as the
pod's user.

## Notes on the Void base

- `python3` on Void is 3.14; `pyproject.toml` allows `>=3.11,<3.15`.
- `base-devel` + the `-devel` headers stay in the image: a few pinned
  dependencies still compile from source on arm64.
- The gateway runs as PID 1 via `exec tini -g`; Kubernetes handles restarts and
  rollouts (no s6 supervision tree).
- `/opt/data/.env` overrides container environment variables inside Hermes. If a
  value "does not take effect", check that file on the volume first.
