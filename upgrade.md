# Upgrading hermes-void

Every pinned version in this repo, where it lives, and the steps to bump it —
Hermes itself, the chart/image, the bundled backends (Firecrawl, Hy-Memory,
Ollama, lightpanda, obscura) and the Hermes plugins that live inside the pod.

## What is pinned where

| Component | Pin | Change means |
| --- | --- | --- |
| Hermes (baked image) | `HERMES_REF` build arg, default in `image/Dockerfile` (cloned at build time) | rebuild the image |
| Hermes (slim image) | `bootstrap.ref` in chart values (also `HERMES_REF` in Compose) | helm upgrade (prepare clones it) |
| Image | `image.tag` (chart values / `HERMES_IMAGE` in Compose), `values.example.yaml`, `docker/.env.example`, `docker/compose.yaml` default | helm upgrade / compose up |
| Chart | `version` + `appVersion` in `chart/Chart.yaml` | bump together with a release |
| Firecrawl | `firecrawl.api.image`, `firecrawl.playwright.image`, `firecrawl.redis.image`, `firecrawl.rabbitmq.image`, `firecrawl.postgres.image` (Compose: `FIRECRAWL_*_IMAGE`) | helm upgrade / compose up |
| Hy-Memory service | `hyMemory.package` (**PyPI pin**, e.g. `hy-memory==2.0.17`; Compose: `MEMORY_PACKAGE`) | delete the venv + restart (see below) |
| Hy-Memory Hermes plugin | `hyMemory.plugin.repo` + `.ref` (git commit; Compose: `HY_PLUGIN_REPO`/`HY_PLUGIN_REF`) | helm upgrade / compose up (prepare re-fetches) |
| Ollama | `ollama.image`, `ollama.model` (Compose: `OLLAMA_IMAGE`, `OLLAMA_MODEL`) | helm upgrade / compose up |
| Embedder contract | `hyMemory.embedder.model` + `hyMemory.embedder.dims` | must match Ollama; dims change invalidates the collection |
| lightpanda | `LIGHTPANDA_VERSION` + its sha256 in `image/Dockerfile` | rebuild the image |
| obscura | `OBSCURA_VERSION` + its sha256 in `image/Dockerfile` | rebuild the image |
| Bundled skills | `skills/` in this repo, copied from the image on every start | rebuild the image (or `kubectl cp` for a test) |
| PM extras | `bootstrap.pmExtras`, `bootstrap.uvExtras` | helm upgrade (prepare reconciles) |
| Hermes plugins (`langfuse`, `google`, `qqbot`, `weixin`, …) | live in the profile's `plugins/` on the PVC, updated in place | `hermes plugins update` in the pod |

Blob-less clones are not used here: the source is cloned inside the Dockerfile
(baked profile) or by `prepare` (slim profile), so the image tag alone never
implies the Hermes version — keep the tag, `bootstrap.ref` and `Chart.yaml`
saying the same thing.

## 1. Hermes: image path (recommended)

Deterministic and survives rebuilds: the image carries the Hermes ref, the pod
reconciles its checkout to it on start.

1. Ask the CLI which release belongs to the channel in use — read-only:

       hermes update --check          # e.g. stable v1.0.7 (364f6582025d)

   `origin/main` is the development channel and is routinely thousands of
   commits ahead; do not ship it.

2. Diff the upstream `pyproject.toml` extras against `bootstrap.uvExtras` and
   `bootstrap.pmExtras` before building. A new extra the agent needs at runtime
   has to be in **both**: `pmExtras` is the PM environment the agent boots
   from; `uvExtras` only builds the checkout venv.

3. Build and publish the image (multi-arch: `amd64` + `arm64`) — pick one:

       # push a v* tag (workflow builds and pushes; tag = image tag)
       git tag v1.0.7-void1 && git push origin v1.0.7-void1

       # or dispatch with explicit inputs
       gh workflow run image.yml -f tag=v1.0.7-void1 -f hermes_ref=v1.0.7

       # or build locally (iterating on the Dockerfile)
       ./scripts/build-local.sh v1.0.7-void1 v1.0.7

   Tag convention: `<hermes-version>-<rev>` (`v1.0.7-void1`); the rev alone never
   says which upstream commit is inside. `-baked` and `-tools` suffixes are
   added by the workflow for those build profiles.

4. Bump the pins in the same commit: `image.tag`, `bootstrap.ref` (slim image),
   `chart/Chart.yaml` (`version`, `appVersion`), `values.example.yaml`, the
   Compose defaults (`docker/compose.yaml`, `docker/.env.example`).

5. Validate, then upgrade:

       helm lint ./chart -f values.example.yaml
       helm template hermes ./chart -n hermes-agent -f values.local.yaml > /dev/null
       helm upgrade hermes ./chart -n hermes-agent -f values.local.yaml --wait
       # helm 4 rejects large release objects server-side: add --server-side=false

   `prepare` runs on the new pod: with `hermes.syncFromImage: true` (default) it
   compares the seed commit with the volume checkout and, when they differ,
   replaces `/opt/data/hermes/src` + `.venv` from the image. The PM stores and
   the Webapp bundle follow the same architecture markers; a store from another
   platform is rebuilt, never trusted.

6. Prove the release that shipped, from the git checkout (not `hermes --version`):

       kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
         git -C /opt/data/hermes/src rev-parse HEAD
       git -C <upstream checkout> rev-parse v1.0.7^{commit}   # must match

   Then run the verification battery at the end of this file.

### Upgrading in the pod instead (`hermes update`)

For a quick bump without rebuilding the image:

    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes update --yes

That pulls upstream into `/opt/data/hermes/src` and re-syncs the venv on the
volume (it survives restarts) — but the next image bump would overwrite it, so
set `hermes.syncFromImage: false` in the values and helm upgrade. With a slim
image also bump `bootstrap.ref` so a fresh volume does not clone the old ref.

Never run `hermes update` on a host that serves a live gateway: it reinstalls
the venv and restarts the gateway, killing the session that asked for it.

## 2. Bundled backends

All three backends (`firecrawl`, `hyMemory`, `ollama`) default to
`enabled: true` and are upgraded by their own pin — no image rebuild for any of
them.

### Firecrawl stack

Bump the five image pins under `firecrawl:` together (api + postgres are the
ones that must speak the same protocol; the Playwright service and its digest
belong to the same upstream release). Then helm upgrade.

- The API serves **`/v2/scrape`**; `/v1/scrape` and `GET /v2/scrape` are not it.
- Postgres keeps its volume: the password is generated once and read back from
  the release Secret, so an upgrade does not rotate it under the database.
- Chart ≥ 0.6.7 ships a `wait-for-deps` init container; on an older chart a cold
  start can crash-loop while Postgres is not yet up.
- Compose: the same pins through `FIRECRAWL_API_IMAGE`,
  `FIRECRAWL_PLAYWRIGHT_IMAGE`, `FIRECRAWL_POSTGRES_IMAGE` (redis and rabbitmq
  are plain tags in `compose.yaml`).

### Hy-Memory sidecar

Two independent pins:

- **The service package** (`hyMemory.package`). The venv is created on the data
  volume only when it is missing (`/opt/data/.venvs/hy-memory`), so a pin bump
  alone does nothing — remove the venv and let the sidecar rebuild it:

      kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hy-memory -- \
        rm -rf /opt/data/.venvs/hy-memory
      kubectl -n hermes-agent rollout restart deploy/hermes-hermes-void

  Needs egress to PyPI. Compose: `docker compose exec hermes rm -rf
  /opt/data/.venvs/hy-memory && docker compose restart hy-memory`.

- **The Hermes plugin** (`hyMemory.plugin.ref`, three files fetched from the
  fork at a pinned commit — the fork is a monorepo and the install scanner
  refuses the tree as a whole). `prepare` re-fetches the files on every start and
  sets `memory.provider hy_memory`, so a new ref lands with the next rollout.

Env var names the service actually reads: `MEMORY_LLM_MODEL`, `MEMORY_LLM_BASE_URL`,
`MEMORY_LLM_API_KEY` (falls back to `LLM_API_KEY` → `OPENAI_API_KEY`),
`MEMORY_EMBEDDER_MODEL`, `MEMORY_EMBEDDER_BASE_URL`, `MEMORY_EMBEDDING_DIMS`,
`MEMORY_VECTOR_STORE`, `MEMORY_DATA_DIR`, `MEMORY_MODE`, `MEMORY_LANGUAGE`. There
is no `MEMORY_EMBEDDING_PROVIDER` alias — wrong names are silently ignored and
the client falls back to OpenAI + 1536 dims.

The API has no auth and binds `127.0.0.1`; it is a sidecar for that reason. Its
readiness probe must stay `exec` (a `tcpSocket` probe dials the pod IP and gets
connection refused forever).

### Ollama (the embedder)

Bump `ollama.image` freely. Changing `ollama.model` is a contract change:
`hyMemory.embedder.model` must match and `hyMemory.embedder.dims` must be the
model's width — the chroma collection is sized at first write, so a mismatch
fails every recall until the store is reset or re-embedded. The chart's
`ollama-pull` step pulls the model on first start; it carries an embedding model
only, never an LLM (the LLM is `hyMemory.llm`, DeepSeek via the pod Secret).

### lightpanda and obscura

These are binaries installed into the image from GitHub releases, checksummed in
`image/Dockerfile`:

    ARG LIGHTPANDA_VERSION=1.0.9
    ARG OBSCURA_VERSION=v0.2.9

Bumping either one means editing the ARG **and** its sha256, then rebuilding and
publishing the image (section 1), then bumping `image.tag`. The MCP entries in
the profile config (`mcp_servers: lightpanda: … /usr/local/bin/lightpanda mcp`,
`obscura: … /usr/local/bin/obscura mcp`) do not change.

After a rollout, confirm the new MCP servers actually connected (a failed
connection is parked for the life of the process — restart the deployment after
fixing the binary or the extra):

    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes mcp test lightpanda
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes mcp test obscura

## 3. Hermes plugins inside the pod

Plugins that Hermes maintains itself (the official catalog: `langfuse`, `google`,
`qqbot`, `weixin`, …) live in the profile's `plugins/` directory on the data PVC,
so they survive image upgrades and pod restarts. Update them in place:

    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes plugins list
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes plugins update --yes

The gateway applies catalog re-pins on its next plugin check (or right away with
`hermes plugins update <name>`); `--yes` is required without a terminal. A
plugin that failed to connect at boot is parked until a restart, so follow a
plugin fix with `kubectl rollout restart deploy/hermes-hermes-void`.

Two plugins are special-cased and do **not** come from the catalog:

- `hy_memory` — pinned fetch by `prepare` (see above).
- anything installed by hand under `plugins/` (no provenance) is skipped by
  `hermes plugins update` and has to be updated by hand or reinstalled.

If an update needs a Python extra, add it to `bootstrap.pmExtras` (and
`uvExtras`) in the values; `prepare` reconciles `pmExtras` against
`hermes pm status` on each start, and the agent boots from the PM environment,
not from the checkout venv.

## 4. Docker Compose

Same pins, environment-driven:

    # 1. edit the pins
    #    docker/.env  -> HERMES_IMAGE, HERMES_REF, HY_PLUGIN_REF,
    #                    FIRECRAWL_*_IMAGE, OLLAMA_IMAGE, OLLAMA_MODEL,
    #                    MEMORY_PACKAGE
    #    (defaults live in docker/compose.yaml and docker/.env.example)
    # 2. pull / up
    docker compose pull
    docker compose up -d

`prepare` is a one-shot service (`restart: "no"`) that runs again on `up` and
re-bootstraps the volume like the chart's init container (clone/ref reconcile,
PM stores, Webapp bundle, skills seed, hy_memory plugin fetch). The Hy-Memory
venv has the same caveat as the chart: a `MEMORY_PACKAGE` bump needs the venv
deleted and the service restarted.

## 5. Verification battery

`hermes doctor` is not proof: call the tools. Run after every upgrade.

    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes -z "use web_extract on https://example.com"          # firecrawl SDK
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes -z "Store in memory: upgrade-token-42"               # hy_memory write
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes -z "What token did I ask you to store?"              # hy_memory recall
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes -z "Use the obscura MCP tool to open https://example.com"
    kubectl -n hermes-agent exec deploy/hermes-hermes-void -c hermes -- \
      hermes -z "Quote the index description of image-toolbox"    # skills seed

Also check, from inside the pod: `/health` 200, `/api/sessions` 401 without a key
and 200 with `Authorization: Bearer $API_SERVER_KEY`, the Webapp login
(`POST /auth/password-login`, `provider: basic`, on the 9120 listener), and `vk.py stats` / `hermes pm
doctor` where the install uses them.

Noise that is not a failure: `hermes doctor` reports `.env file missing` (env
comes from the Secret) and an outdated config version (the chart seed is
partial; `hermes config migrate < /dev/null` stamps it).

## 6. Rollback

- `helm rollback hermes <revision> -n hermes-agent` (image + values go back
  together), or revert the pin commit and helm upgrade.
- All PVCs are retained (`helm.sh/resource-policy: keep` + `Retain` storage
  class), so data survives a rollback; the checkout on the volume is reconciled
  back to the restored image's seed commit when `syncFromImage` is true.
- If a backend upgrade touched its volume (a deleted Hy-Memory venv, a new
  embedding model on a different dims), rolling the image back does not roll the
  volume back: rebuild the venv or reset the collection as needed.
- Compose: put the old `HERMES_IMAGE` back in `.env` and `docker compose up -d`.

## Checklist before opening a PR

    helm lint ./chart -f values.example.yaml
    helm template x ./chart -f values.example.yaml > /dev/null

Run the sanitisation grep for internal cluster/host/person names as well, over
the new docs. Everything versioned is in English and free of internal names,
credentials or personal ids; `values.local.yaml` (real values, credentials,
cluster names) stays gitignored.
