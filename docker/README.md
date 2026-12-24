# Hermes Agent on Void Linux — Docker Compose

Same image and the same layout the [Helm chart](../chart) installs, without
Kubernetes. One data volume at `/opt/data`, a `prepare` step that bootstraps it,
the gateway, a **Hy-Memory sidecar** that shares the gateway's network namespace
(so it stays on loopback, exactly like in the chart), the **Ollama** that embeds
for it, and the self-hosted **Firecrawl** stack for web extraction.

## Quick start

    cd docker
    cp .env.example .env          # fill in the credentials
    docker compose up -d

First start takes a while: `prepare` clones the pinned Hermes ref into the
volume, syncs the venv, installs the PM stores and builds the Webapp renderer
(about 5 minutes, ~2.6 GB), the Hy-Memory sidecar builds its venv, and Ollama
pulls the embedding model. Every later start skips all of it — the markers on the
volume say the work is done.

    docker compose ps
    docker compose logs -f prepare
    docker compose logs -f hermes

The api_server listens on `127.0.0.1:8642` and the Webapp on `127.0.0.1:9120`
(`HERMES_BIND` changes the interface, `HERMES_API_PORT` / `HERMES_WEBAPP_PORT`
the host-side ports). Keep the loopback bind: the api_server is authenticated by
`API_SERVER_KEY` (Bearer) and the Webapp by `HERMES_DASHBOARD_BASIC_AUTH_*` —
which is a login form served at `/login`, not
an HTTP Basic header. Neither should face a public network on its own; put a
reverse proxy in front if you need that.

    # one-shot chat inside the container
    docker compose exec hermes hermes -z "what is on your data volume?"
    # reach the gateway from the host
    hermes peer add hermes --url http://127.0.0.1:8642 --key "$API_SERVER_KEY"

## Use it from a phone

**Telegram** is the one that needs no exposure: put the bot token and your
numeric user id in `.env` (`TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS`) and
`docker compose up -d`. The gateway polls Telegram outbound, so nothing has to
reach the container. Bot from **@BotFather** (`/newbot`), user id from
**@userinfobot**. In groups, **@BotFather → `/setprivacy` → Disable** plus the
chat id in `TELEGRAM_GROUP_ALLOWED_CHATS`. `telegram.require_mention: true` is
already in `config.example.yaml`. Use a token no other gateway polls, or both
fight over `getUpdates`.

**Hermes Mobile** (iOS/Android) connects to a Hermes you run over home Wi-Fi,
Tailscale, HTTPS or SSH, and its chats land in this install's Webapp under the
`mobile` label — so what it needs is the Webapp listener reachable from the
phone, with the login set. The stack already sets
`HERMES_DASHBOARD_BASIC_AUTH_*` from `.env`; the blocker is the bind:
`HERMES_BIND=127.0.0.1` means only this host can reach it. Either tunnel
(`ssh -L 9120:127.0.0.1:9120 host`), or set `HERMES_BIND` to the tailnet/LAN
address. Only do that on a network you trust: the password provider is one
shared credential, and anyone signed in runs commands as the container's user.

The Webapp is also just a web app — open it in the phone browser instead of
installing anything.

## What runs

- **prepare** — runs once to completion. Clones `HERMES_REF` (default `v1.0.6`)
  into `/opt/data/hermes`, `uv sync`s the venv, installs the PM stores
  (tool closure + extras), builds the Webapp renderer, installs the skills the
  image ships (`skills/` in this repo → `/opt/data/skills`) and wires the
  `hy_memory` memory provider. It is the chart's `prepare` initContainer in
  plain shell; a second run on a bootstrapped volume is a no-op.
- **hermes** — the gateway (`gateway run`), which also serves the Webapp on its
  own listener; `hermes-run.sh` execs it and forwards signals. Data, config and
  skills all live on the `hermes-data` volume.
- **hy-memory** — the recall service. `network_mode: service:hermes`, so it
  binds `127.0.0.1:19527` inside the gateway's namespace: no port, no
  authentication surface. Its venv is provisioned once on the data volume.
- **ollama** + **ollama-pull** — the embedder (`bge-m3`, 1024 dims) and the
  one-shot pull that makes the model exist before Hy-Memory embeds anything.
- **firecrawl-api / -playwright / -redis / -rabbitmq / -postgres** — the
  self-hosted web extraction stack, reachable by the agent as
  `http://firecrawl-api:3002` through `FIRECRAWL_API_URL`.
  Note: the pinned Firecrawl build (`2.11.974`) rejects two request-body keys
  Hermes' provider still sends (`storeInCache`, `maxAge`), so `web_extract` logs
  an `unrecognized_keys` warning and the call is served by the fallback path
  instead. The scrape still returns; bump `FIRECRAWL_API_IMAGE` when upstream
  accepts that body.

Every third-party image is pinned to a version tag, the same way the Hermes ref
is (Firecrawl `2.11.974` + its `sha-…` playwright/postgres builds, Ollama
`0.40.23`). Nothing tracks `:latest`; moving one is a deliberate edit in
`compose.yaml` or `.env`.

Anything you do not want can go: delete the service from `compose.yaml` and the
variable that points at it in `.env` (for example, drop `ollama` + `ollama-pull`
and point `MEMORY_EMBEDDER_BASE_URL` at an Ollama you already run).

## Config, skills, upgrades

The profile config is seeded from `config.example.yaml` and then lives, writable,
at `/opt/data/config.yaml` on the volume — Hermes rewrites its own config
(schema migrations, `hermes config set`), so it is not a read-only mount:

    docker compose exec hermes hermes config set agent.max_turns 200
    docker compose exec hermes hermes config edit

Skills the image ships are copied over `/opt/data/skills` on every `prepare`
run, so they follow an image upgrade; everything else in that directory is left
alone.

Upgrade by bumping `HERMES_IMAGE` in `.env` and running `docker compose up -d`:
`prepare` reconciles the checkout with the new image's seed (or re-clones when
the image is slim), and the gateway restarts on the new tag. `hermes update`
inside the container works too — the checkout is a real git repository on the
volume — but with a slim image the next image bump re-clones over it.

## Backups

Everything that matters is on three named volumes: `hermes-data` (checkout,
`state.db`, sessions, memories, config, skills), `ollama-data` (models) and
`firecrawl-pg` (the extraction queue database). The last two are caches you can
lose.

    docker run --rm -v hermes_hermes-data:/data -v "$PWD":/backup alpine \
        tar czf /backup/hermes-data-$(date +%F).tar.gz -C /data .

(volume prefix is the compose project name, `hermes` unless you set `-p`.)
