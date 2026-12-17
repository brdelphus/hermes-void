#!/usr/bin/python3
"""Publish a profile's live config.yaml back to a ConfigMap.

The chart seeds config.yaml from a ConfigMap into the config volume; Hermes then
rewrites that file in place (schema migrations, `hermes config set`, the
multiplex flag), so the seed ConfigMap and the running config drift apart. This
sidecar closes the loop: it watches the file the agent actually uses, strips
every value the pod received from its Secret, and writes the sanitized copy to a
ConfigMap the pod owns (never the Helm-rendered seed, which an upgrade resets).

Secret handling is value-based, not name-based. A leaf equal to the value of a
credential-looking environment variable becomes `${VAR}`, which Hermes expands
when it loads the config (`hermes_cli.config._expand_env_vars`). A leaf whose
name looks like a credential and still holds a literal aborts the publication:
a credential in a ConfigMap is a leak, so the sidecar logs which key blocked it
and writes nothing. Set PUBLISH_ALLOW_LITERAL_KEYS for non-secret placeholders.

Environment:
  PUBLISH_PROFILES     comma separated `profile=path/to/config.yaml`
  PUBLISH_CONFIG_MAP   base ConfigMap name (default profile keeps it verbatim,
                       other profiles get `<base>-<profile>`)
  PUBLISH_NAMESPACE    namespace to write in
  PUBLISH_INTERVAL     seconds between checks (default 30)
  PUBLISH_ALLOW_LITERAL_KEYS  comma separated leaf names allowed to stay literal
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

NS = os.environ.get("PUBLISH_NAMESPACE") or Path(
    "/var/run/secrets/kubernetes.io/serviceaccount/namespace").read_text().strip()
BASE_NAME = os.environ.get("PUBLISH_CONFIG_MAP", "")
INTERVAL = int(os.environ.get("PUBLISH_INTERVAL", "30") or "30")
ALLOW_LITERAL = {
    k.strip() for k in os.environ.get("PUBLISH_ALLOW_LITERAL_KEYS", "").split(",") if k.strip()
}

# An env var whose NAME looks like this is a credential: its value is replaced by
# a ${VAR} reference wherever it appears in the config.
SECRET_ENV_NAME = re.compile(r"(KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|COOKIE|AUTH)", re.I)
# A leaf whose NAME looks like this may not hold a literal.
SECRET_LEAF_NAME = re.compile(r"(api[_-]?key|apikey|key$|token|password|passwd|secret|credential|auth|cookie)", re.I)
REF = re.compile(r"^\$\{[A-Za-z_][A-Za-z0-9_]*\}$")
LEAF_LINE = re.compile(r"^\s*(?:-\s*)?([A-Za-z0-9_.\-]+)\s*:\s*(.*?)\s*$")
PLACEHOLDERS = {
    "", "~", "null", "none", "true", "false", "yes", "no", "placeholder", "changeme",
    "dummy", "xxx", "not-needed", "not_needed", "local", "example",
}


def log(msg: str) -> None:
    print(f"config-publish: {msg}", flush=True)


def secret_env_values() -> list[tuple[str, str]]:
    """(name, value) of credential-looking env vars, longest value first."""
    out = [(k, v) for k, v in os.environ.items() if SECRET_ENV_NAME.search(k) and len(v) >= 8]
    out.sort(key=lambda kv: len(kv[1]), reverse=True)
    return out


def looks_like_secret(literal: str) -> bool:
    return len(literal) >= 16 and any(c.isdigit() for c in literal) and any(c.isalpha() for c in literal)


def sanitize(text: str) -> tuple[str, list[str]]:
    """Replace secret values with ${VAR} refs; return (text, blocking leaf names)."""
    for name, value in secret_env_values():
        if value in text:
            text = text.replace(value, "${%s}" % name)
    blocking: list[str] = []
    for line in text.splitlines():
        m = LEAF_LINE.match(line)
        if not m:
            continue
        leaf, raw = m.group(1), m.group(2)
        if not SECRET_LEAF_NAME.search(leaf) or leaf in ALLOW_LITERAL:
            continue
        value = raw.strip().strip("\"'").strip()
        if REF.match(value) or value.lower() in PLACEHOLDERS:
            continue
        if looks_like_secret(value):
            blocking.append(leaf)
    return text, blocking


def kubectl(*args: str, stdin: str | None = None) -> tuple[int, str, str]:
    env = dict(os.environ, HOME="/tmp")
    proc = subprocess.run(
        ["kubectl", "-n", NS, *args], input=stdin, capture_output=True, text=True, env=env
    )
    return proc.returncode, proc.stdout, proc.stderr.strip()


def current_data(name: str) -> dict | None:
    rc, out, err = kubectl("get", "configmap", name, "-o", "json")
    if rc != 0:
        if "NotFound" in err or "not found" in err.lower():
            return None
        raise RuntimeError(f"get configmap {name}: {err}")
    return json.loads(out).get("data") or {}


def publish(profile: str, path: Path) -> None:
    if not path.is_file():
        log(f"{profile}: no config at {path}, skipping")
        return
    text, blocking = sanitize(path.read_text(encoding="utf-8"))
    name = BASE_NAME if profile == "default" else f"{BASE_NAME}-{profile}"
    if blocking:
        log(
            f"{profile}: NOT publishing {name} — these leaves hold a literal that looks like a "
            f"credential: {', '.join(sorted(set(blocking)))}. Move the value into the Secret and "
            f"reference it as ${{VAR}} (or allow it with configPublish.allowLiteralKeys)."
        )
        return

    labels = {
        "app.kubernetes.io/managed-by": "hermes-void-config-publisher",
        "hermes-void/published-config": profile,
    }
    annotations = {
        "hermes-void/published-at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "hermes-void/published-from": os.environ.get("HOSTNAME", "pod"),
    }

    data = current_data(name)
    if data is not None and data.get("config.yaml") == text:
        return  # unchanged: do not touch the object (no resourceVersion churn)

    if data is None:
        manifest = {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": name, "namespace": NS, "labels": labels, "annotations": annotations},
            "data": {"config.yaml": text},
        }
        rc, _, err = kubectl("create", "-f", "-", stdin=json.dumps(manifest))
        log(f"{profile}: created {name}" if rc == 0 else f"{profile}: create {name} failed: {err}")
        return

    patch = {"metadata": {"labels": labels, "annotations": annotations}, "data": {"config.yaml": text}}
    with open("/tmp/config-publish-patch.json", "w", encoding="utf-8") as fh:
        json.dump(patch, fh)
    rc, _, err = kubectl("patch", "configmap", name, "--type", "merge", "--patch-file", "/tmp/config-publish-patch.json")
    log(f"{profile}: published {name}" if rc == 0 else f"{profile}: patch {name} failed: {err}")


def main() -> int:
    specs: list[tuple[str, Path]] = []
    for item in os.environ.get("PUBLISH_PROFILES", "").split(","):
        item = item.strip()
        if not item or "=" not in item:
            continue
        profile, location = item.split("=", 1)
        specs.append((profile.strip(), Path(location.strip())))
    if not specs or not BASE_NAME:
        log("PUBLISH_PROFILES / PUBLISH_CONFIG_MAP not set — nothing to publish")
        return 1
    log(f"watching {', '.join(str(p) for _, p in specs)} every {INTERVAL}s")
    while True:
        for profile, path in specs:
            try:
                publish(profile, path)
            except Exception as exc:  # keep the sidecar alive across API hiccups
                log(f"{profile}: {exc}")
        time.sleep(INTERVAL)


if __name__ == "__main__":
    sys.exit(main())
