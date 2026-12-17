---
name: image-toolbox
description: "Use when a fetch needs a real browser or an image CLI."
version: 1.0.0
author: Valéria
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [lightpanda, obscura, firecrawl, chromium, browser, scraping, waf, xbps, kubectl, helm, toolbox]
triggers:
  - "lightpanda"
  - "obscura"
  - "chromium"
  - "headless browser"
  - "scrape"
  - "WAF"
  - "web extract"
---

# Image toolbox

Everything this image ships beyond the Hermes core, and how to call it. What is
here was verified inside a running container — do not assume the `TOOLBOX=full`
extras exist in a slim build.

## When to Use

- a fetch/extract that `web_fetch`/Firecrawl got wrong (JS shell, WAF, no
  markdown), and you want a browser you control
- a page that must be rendered and dumped as markdown, text, links or a PNG
- a screenshot or a cookie jar from an anti-bot page
- you need to know whether a CLI (kubectl, helm, xbps, uv, jq, rg…) is present
  before shelling out to it

## Browsers shipped here

| binary | path | what it is |
|---|---|---|
| `lightpanda` | `/usr/local/bin/lightpanda` | lightweight headless browser, CDP |
| `obscura` | `/usr/local/bin/obscura` | stealth headless browser, CDP |
| `obscura-worker` | `/usr/local/bin/obscura-worker` | obscura helper |
| Chromium | `/opt/data/tools/chromium-*/chrome-linux64/chrome` | installed by `hermes pm install`, **not** on `PATH` |

`browser.engine` defaults to `auto` = Chromium, so the built-in browser toolset
never touches lightpanda or obscura unless the config says so. `hermes doctor`
prints which engine and which web backend are actually active.

## lightpanda

```bash
lightpanda fetch --dump markdown https://example.com     # html|markdown|png|pdf|semantic_tree|structured_data
lightpanda serve --port 9222                             # CDP websocket
lightpanda mcp                                           # MCP server (stdio, or --port for HTTP)
lightpanda fetch --json https://a https://b              # multiple URLs need --json
```

- `--dump markdown` cannot be combined with `--dump-selector`, `--wait-selector`,
  `--wait-script` or `--inject-script` — those need the DOM.
- cheaper and faster than Chromium for text extraction; not a Chromium drop-in
  (it only exposes the CDP root websocket), so do not make it the engine if a
  workflow depends on full Chromium CDP.

## obscura

```bash
obscura fetch https://example.com --dump markdown         # html|text|links|markdown|cookies|assets|original
obscura --stealth fetch https://example.com --dump text   # consistent fingerprint (+ TLS impersonation, tracker blocking)
obscura serve -p 9222                                     # CDP server
obscura mcp --slim                                        # MCP server, compact tool set
obscura identity list                                     # named proxy/profile/timezone/UA bundles
```

- private addresses (loopback, RFC1918, link-local) are **blocked by default**
  (SSRF guard): add `--allow-private-network` (or
  `OBSCURA_ALLOW_PRIVATE_NETWORK=1`) to fetch `http://localhost:N` or a LAN IP.
- `--dump original` skips the browser and streams the raw body — use it for
  images, JSON, JS, CSS.
- `--dump cookies` returns the browser jar as JSON, including `HttpOnly` — the
  way to lift a session token set by an anti-bot challenge.
- `--dump assets` lists every sub-resource the rendered page referenced.

## Web backends this stack configures

- Firecrawl (self-hosted, `FIRECRAWL_API_URL`) — the default `web.backend`;
  `hermes doctor` shows `web search (firecrawl)` and `web extract (firecrawl)`.
- Hy-Memory on `127.0.0.1:19527` — recall over past sessions.
- Ollama on `11434` — embedder for Hy-Memory only (`bge-m3`, 1024 dims), not an
  LLM you can chat with.

## CLI inventory

Always present: `kubectl`, `helm`, `git`, `jq`, `yq`, `rg`, `fd`, `sqlite3`,
`uv`, `python3` (the Hermes venv), `ssh`, `rsync`, `sudo`, `tini`, and
`xbps-install` (this is Void Linux).

Only with `TOOLBOX=full` (absent in the slim build — check with
`command -v` before relying on it): `terraform`, `packer`, `kustomize`, `doctl`,
`k9s`, `sops`, `age`, `gnupg`, `restic`, `skopeo`, `fzf`, `bat`, `delta`,
`jless`, `httpie`, `vim`, `nano`, `tmux`, `strace`, `tcpdump`, `netcat`,
`socat`, `iproute2`, `bind-utils`, `whois`, `mtr`, `iperf3`, `htop`, `ncdu`,
`dust`, `parallel`, `aws`, `az`, `oci`.

## Pitfalls

- The container's `sh` runs with `set -e`: a `command -v missing` inside a `for`
  loop aborts the whole script (exit 127). Guard probes with `|| true` or `if`.
- `xbps-install -Syu` first — installing a single package on the stale rootfs
  aborts with `liblastlog2 … breaks util-linux`.
- Both browsers ship an MCP server and the stack registers them
  (`mcp_servers: lightpanda`, `obscura --slim --stealth`). They arrive as
  **deferred** tools: `tool_search` finds `mcp__lightpanda__*` /
  `mcp__obscura__*`, then `tool_describe` + `tool_call` run them. Nothing in the
  prompt until you look.
- A session runs from the PM environment (`$HERMES_HOME/installs/<key>/…`), not
  from `~/.venv`. Installing the SDK with `uv sync --extra mcp` there does
  **nothing** for the agent — the gateway still reports *"the 'mcp' Python SDK
  is not installed"*. Use `hermes pm install --extra mcp`.
- Chromium lives in the pm store, not on `PATH`; find it with
  `ls -d /opt/data/tools/chromium-*/chrome-linux64/chrome`.
