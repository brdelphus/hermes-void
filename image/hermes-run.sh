#!/usr/bin/env bash
# Supervises what runs in the container: the main Hermes process (the container
# args — `gateway run` by default) plus the web dashboard when HERMES_DASHBOARD
# is truthy.
#
# The dashboard SPA is compiled into the image (HERMES_WEB_DIST) and started
# with --skip-build, so the pod never needs node or pnpm. A non-loopback bind
# engages Hermes' auth gate: the dashboard refuses to start unless an auth
# provider is configured (HERMES_DASHBOARD_BASIC_AUTH_USERNAME +
# _PASSWORD + _SECRET, or the OAuth variables). That fail-closed behaviour is
# Hermes', not the image's — read the log line it prints and configure the auth
# variables in the pod env.
#
# Lifetime: the container lives and dies with the main process; when it exits
# the dashboard is stopped too. A dashboard that exits on its own is logged and
# the gateway keeps serving (Kubernetes restarts the pod if that crashes).
set -u

HERMES="${HERMES_BIN:-$HERMES_HOME/hermes/.venv/bin/hermes}"
[ -x "$HERMES" ] || HERMES=hermes

truthy() {
    case "${1:-}" in
        1|true|TRUE|True|yes|YES|Yes|on|ON) return 0 ;;
        *) return 1 ;;
    esac
}

dash_pid=""

stop_dashboard() {
    if [ -n "$dash_pid" ] && kill -0 "$dash_pid" 2>/dev/null; then
        kill -TERM "$dash_pid" 2>/dev/null || true
        wait "$dash_pid" 2>/dev/null || true
    fi
}

if truthy "${HERMES_DASHBOARD:-}"; then
    dash_host="${HERMES_DASHBOARD_HOST:-0.0.0.0}"
    dash_port="${HERMES_DASHBOARD_PORT:-9119}"
    echo "[hermes-run] starting the dashboard on ${dash_host}:${dash_port}" >&2
    "$HERMES" dashboard --host "$dash_host" --port "$dash_port" --no-open --skip-build &
    dash_pid=$!
fi

"$HERMES" "$@" &
main_pid=$!

trap 'echo "[hermes-run] signal received; stopping" >&2; stop_dashboard; kill -TERM "$main_pid" 2>/dev/null; wait "$main_pid" 2>/dev/null; exit 143' TERM INT

wait "$main_pid"
rc=$?
stop_dashboard
exit "$rc"
