#!/bin/sh
# Bootstrap the Hermes data volume for the Docker Compose stack.
#
# This is the chart's `prepare` initContainer in plain shell: same layout, same
# steps, no cluster. Everything lives under /opt/data (one volume): the git
# checkout with its venv, the PM stores, state.db, sessions, memories, the
# profile config and the skills directory. It is idempotent — a start on a
# volume that is already bootstrapped is a no-op.
set -eu
DATA=/opt/data
REPO="${HERMES_REPO:-https://github.com/NousResearch/hermes-agent.git}"
REF="${HERMES_REF:-v1.0.6}"
# shellcheck disable=SC2086
UV_EXTRAS="${UV_EXTRAS:---extra firecrawl --extra messaging --extra uvloop --extra mcp}"
# `hermes pm install --extra <name>`; the venv the gateway runs from is the PM
# environment, so an extra is only usable from the session once PM installs it
# here (an extra in UV_EXTRAS alone is invisible to the running agent).
PM_EXTRAS="${PM_EXTRAS:---extra web --extra mcp --extra firecrawl}"
HY_PLUGIN_REPO="${HY_PLUGIN_REPO:-brdelphus/Hy-Memory}"
HY_PLUGIN_REF="${HY_PLUGIN_REF:-d8138b501a755f662a024f7e8eb879613eabf1d3}"
HY_PLUGIN_PATH="${HY_PLUGIN_PATH:-plugins/hermes/hy_memory}"

mkdir -p "$DATA/projects" "$DATA/.cache" "$DATA/tools" "$DATA/profiles" "$DATA/.kube"

# Profile config seed. The seed is a file in the repo (config.example.yaml),
# mounted read-only at /seed/config.yaml; the live file is writable because
# Hermes rewrites its own config (schema migrations, `hermes config set`).
if [ ! -s "$DATA/config.yaml" ] && [ -s /seed/config.yaml ]; then
    cp /seed/config.yaml "$DATA/config.yaml"
    echo "prepare: seeded $DATA/config.yaml from config.example.yaml"
fi

# Hermes is a git checkout on the volume, so `hermes update` inside the
# container survives restarts. A baked image carries a ready seed at
# /opt/hermes/seed; a slim one carries nothing and the checkout is cloned here
# against the pinned ref. Both end with the same tree in the same place.
SEED=/opt/hermes/seed
CHECKOUT="$DATA/hermes"
seed_arch=$(cat "$SEED/ARCH" 2>/dev/null || echo "")
host_arch=$(uname -m)
vol_arch=$(cat "$CHECKOUT/ARCH" 2>/dev/null || echo "")
if [ -d "$CHECKOUT/src/.git" ] && { [ -n "$seed_arch" ] && [ "$seed_arch" != "$host_arch" ] || { [ -n "$vol_arch" ] && [ "$vol_arch" != "$host_arch" ]; }; }; then
    echo "prepare: re-seeding hermes checkout for $host_arch (seed=$seed_arch volume=$vol_arch)"
    rm -rf "$CHECKOUT/src" "$CHECKOUT/.venv" "$CHECKOUT/ARCH"
fi
if [ -d "$SEED/src" ] && [ -n "$seed_arch" ] && [ "$seed_arch" != "$host_arch" ]; then
    echo "prepare: this image's seed is for $seed_arch and the host is $host_arch; use the slim image so the checkout is built here" >&2
    exit 1
fi
if [ ! -d "$CHECKOUT/src/.git" ]; then
    mkdir -p "$CHECKOUT"
    if [ -d "$SEED/src" ]; then
        echo "prepare: seeding hermes git checkout from the image"
        rm -rf "$CHECKOUT/src" "$CHECKOUT/.venv"
        cp -a "$SEED/src" "$CHECKOUT/src"
        cp -a "$SEED/.venv" "$CHECKOUT/.venv"
    else
        # The venv is built against the repo's own uv.lock: plain pip cannot
        # resolve this graph (the project overrides pillow through
        # [tool.uv] override-dependencies).
        echo "prepare: cloning hermes $REF into $CHECKOUT/src"
        rm -rf "$CHECKOUT/src" "$CHECKOUT/.venv"
        git clone --depth 1 --branch "$REF" "$REPO" "$CHECKOUT/src"
        (
            cd "$CHECKOUT/src"
            # shellcheck disable=SC2086
            UV_CACHE_DIR="$DATA/.cache/uv" uv sync --frozen --no-dev --link-mode=copy $UV_EXTRAS
        )
    fi
elif [ -d "$SEED/src" ]; then
    seed_head=$(git -C "$SEED/src" rev-parse HEAD 2>/dev/null || echo none)
    vol_head=$(git -C "$CHECKOUT/src" rev-parse HEAD 2>/dev/null || echo none)
    if [ "$seed_head" != "$vol_head" ]; then
        echo "prepare: reconciling hermes checkout $vol_head -> $seed_head (image)"
        rm -rf "$CHECKOUT/src" "$CHECKOUT/.venv"
        cp -a "$SEED/src" "$CHECKOUT/src"
        cp -a "$SEED/.venv" "$CHECKOUT/.venv"
    fi
fi
if [ -n "$seed_arch" ] && [ "$seed_arch" = "$host_arch" ]; then echo "$seed_arch" > "$CHECKOUT/ARCH"; else echo "$host_arch" > "$CHECKOUT/ARCH"; fi

# PM stores: Hermes' package manager keeps the tool closure in $DATA/tools
# (ffmpeg, node, npm, pnpm, python, ripgrep, chromium, cua-driver) and each
# installed extra in $DATA/installs/<key>/. A baked image ships both; a slim one
# installs them here. The marker is `uname -m`: a store built for another
# platform is rebuilt, never trusted. --tools-only must run before the extras
# (an extra alone aborts with "tools not on PATH before venv sync").
if [ -x "$CHECKOUT/.venv/bin/hermes" ]; then
    for store in tools installs; do
        store_arch=$(cat "$DATA/$store/ARCH" 2>/dev/null || echo "")
        if [ "$store_arch" = "$host_arch" ]; then continue; fi
        rm -rf "$DATA/$store"
        if [ -d "/opt/hermes/seed-$store" ]; then
            cp -a "/opt/hermes/seed-$store" "$DATA/$store"
            echo "prepare: seeded pm $store from the image ($host_arch)"
        else
            echo "prepare: installing pm $store from the network ($host_arch)"
            if [ "$store" = tools ]; then
                HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/hermes" pm install --tools-only
            else
                # shellcheck disable=SC2086
                HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/hermes" pm install $PM_EXTRAS
            fi
        fi
        echo "$host_arch" > "$DATA/$store/ARCH"
    done
    # Extras in PM_EXTRAS are reconciled on every start: `hermes pm status`
    # records the ones the venv already carries, so an extra added by an upgrade
    # lands on an existing volume without a rebuild.
    have=$(HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/hermes" pm status 2>/dev/null \
        | jq -r '.feature_list // [] | join(" ")' 2>/dev/null || echo "")
    missing=""
    for extra in $PM_EXTRAS; do
        case "$extra" in
            --extra) continue ;;
            *) case " $have " in *" $extra "*) ;; *) missing="$missing --extra $extra" ;; esac ;;
        esac
    done
    if [ -n "$missing" ]; then
        echo "prepare: installing pm extras:$missing"
        # shellcheck disable=SC2086
        HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/hermes" pm install $missing
    fi
else
    echo "prepare: no hermes in $CHECKOUT/.venv — skipping pm stores" >&2
fi

# Webapp renderer: the gateway's browser workspace (`hermes dashboard` is
# deprecated upstream and replaces nothing here). A baked image compiles it into
# the tree; a slim one has no node until the PM closure lands, so the build runs
# here, once per volume, with the node Hermes installed itself (the receipt is
# only trusted from the PM node — a distro node does not count).
DIST="$CHECKOUT/src/apps/desktop/dist-webapp"
if [ ! -s "$DIST/index.html" ] && [ -x "$CHECKOUT/.venv/bin/python" ]; then
    echo "prepare: building the Webapp renderer"
    (
        cd "$CHECKOUT/src"
        HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/python" -c 'from pathlib import Path; from hermes_cli.source_build import build_source_webapp, source_build_env; build_source_webapp(Path.cwd(), env=source_build_env(explicit=True), explicit=True)'
    ) || { echo "prepare: the Webapp build failed" >&2; exit 1; }
    test -s "$DIST/index.html"
    rm -rf "$CHECKOUT/src/node_modules" "$CHECKOUT/src/web/node_modules" \
           "$CHECKOUT/src/ui-tui/node_modules" "$CHECKOUT/src/apps/"*/node_modules \
           "$CHECKOUT/src/.build"
    echo "prepare: Webapp renderer built ($(du -sh "$DIST" | cut -f1))"
fi

# Bundled skills: the image ships the repo's skills/ tree at
# /opt/hermes/skills-seed. Installed on every start, so they follow an image
# upgrade; everything else in the directory is left alone.
if [ -d /opt/hermes/skills-seed ]; then
    mkdir -p "$DATA/skills"
    cp -a /opt/hermes/skills-seed/. "$DATA/skills/"
    echo "prepare: bundled skills -> $DATA/skills ($(ls /opt/hermes/skills-seed | tr '\n' ' '))"
fi

# Hermes memory provider. Two things have to be true before the gateway starts:
# the hy_memory plugin sits in the profile's plugins/ directory and the profile
# config selects it. The plugin is fetched at a pinned commit (three small
# files) rather than cloned — the repo is a monorepo and its install scanner
# refuses the tree as a whole.
mkdir -p "$DATA/plugins/hy_memory"
for f in __init__.py plugin.yaml provider.py; do
    curl -fsSL "https://raw.githubusercontent.com/$HY_PLUGIN_REPO/$HY_PLUGIN_REF/$HY_PLUGIN_PATH/$f" \
        -o "$DATA/plugins/hy_memory/$f" \
        || { echo "prepare: could not fetch the hy_memory plugin ($f)" >&2; exit 1; }
done
echo "prepare: hy_memory plugin -> $DATA/plugins/hy_memory"
if [ -x "$CHECKOUT/.venv/bin/hermes" ] && [ -s "$DATA/config.yaml" ]; then
    HERMES_HOME="$DATA" HOME="$DATA" "$CHECKOUT/.venv/bin/hermes" config set memory.provider hy_memory || \
        echo "prepare: could not set memory.provider" >&2
fi

echo "prepare: done"
