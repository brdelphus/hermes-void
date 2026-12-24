#!/usr/bin/env bash
# Supervises the main Hermes process — the container args, `gateway run` by
# default. There is nothing else to babysit: the Webapp and the HTTP API are
# listeners on the gateway itself, not separate processes (the standalone
# `hermes dashboard` this script used to start is deprecated upstream).
#
# The renderer bundle is compiled into the image / the data volume and named by
# HERMES_WEBAPP_DIST, so the pod never needs node or pnpm. A non-loopback
# webapp.host or a webapp.public_url engages Hermes' sign-in gate and the gateway
# refuses to serve the Webapp without an auth provider
# (HERMES_DASHBOARD_BASIC_AUTH_USERNAME + _PASSWORD + _SECRET, or the OAuth
# variables). That fail-closed behaviour is Hermes', not the image's — read the
# log line it prints and configure the auth variables in the pod env.
#
# Lifetime: the container lives and dies with the main process; a signal is
# forwarded as TERM so Hermes can close its listeners on the way out.
set -u

HERMES="${HERMES_BIN:-$HERMES_HOME/hermes/.venv/bin/hermes}"
[ -x "$HERMES" ] || HERMES=hermes

"$HERMES" "$@" &
main_pid=$!

trap 'echo "[hermes-run] signal received; stopping" >&2; kill -TERM "$main_pid" 2>/dev/null; wait "$main_pid" 2>/dev/null; exit 143' TERM INT

wait "$main_pid"
exit $?
