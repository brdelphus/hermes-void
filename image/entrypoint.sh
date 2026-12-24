#!/bin/sh
# Entrypoint for the Hermes Agent image built on Void Linux.
set -e

export HERMES_HOME="${HERMES_HOME:-/opt/data}"

# Hermes is installed as a git checkout on the volume ($HERMES_HOME/hermes),
# seeded from /opt/hermes/seed by the bootstrap initContainer on first start.
# The checkout is what `hermes update` pulls and the venv is what `uv sync`
# rewrites, so an in-pod update outlives the pod. The copy below is only a
# safety net for a start that skipped the bootstrap.
INSTALL="$HERMES_HOME/hermes"
if [ ! -d "$INSTALL/src/.git" ]; then
    if [ -d /opt/hermes/seed/src ]; then
        echo "hermes-entrypoint: seeding the git checkout from /opt/hermes/seed"
        mkdir -p "$INSTALL"
        cp -a /opt/hermes/seed/src "$INSTALL/src"
        cp -a /opt/hermes/seed/.venv "$INSTALL/.venv"
    else
        # The slim image carries no checkout: the chart's `prepare` initContainer
        # is what clones it onto the volume. Reaching this point means the pod
        # started without it, and nothing here can install Hermes.
        echo "hermes-entrypoint: no hermes checkout at $INSTALL and no seed in the image;" >&2
        echo "  the prepare initContainer must run first (see the chart's bootstrap ConfigMap)." >&2
        exit 1
    fi
fi
export PATH="$INSTALL/.venv/bin:/opt/hermes/bin:${PATH}"

mkdir -p "$HERMES_HOME"

# s6 (the upstream supervisor) does not exist on Void; the gateway is a plain
# foreground process. It still runs as PID 1, so hand it to tini: without a
# reaper, any orphaned grandchild from a tool call stays as a zombie until the
# pod restarts, and Hermes warns about exactly that at startup.
if [ "$#" -eq 0 ]; then
    set -- gateway run
fi

# hermes-run execs the main Hermes process and forwards signals (see
# ./hermes-run.sh). The Webapp is a listener on that same gateway process.
exec tini -g -- /usr/local/bin/hermes-run "$@"
