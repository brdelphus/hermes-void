# Skill audit

What an installed skill costs, how to measure it, and how to run the audit
inside a hermes-void install (Helm chart or Docker Compose).

## What costs tokens

A skill has two parts and only one of them is always loaded:

- **The index line** — `name` + `description` — goes into the prompt on **every**
  message, whether the skill fires or not. An unused skill still costs its index
  line every turn.
- **The body** (`SKILL.md` and everything it links) is loaded only when the skill
  is selected. An unused skill costs **zero** body tokens.

So the number to reduce is the index, not the body, and the cheapest way is to
turn off (not delete) the skills nobody uses. `skills.disabled` in the profile
config does that; the files stay on disk and one config edit brings them back.

Two audits are worth running:

| Audit | What it answers | Where it lives |
| --- | --- | --- |
| `hermes-skill-audit` | counts, categories, duplicates, stale skills, usage | shipped in `skills/hermes-skill-audit/` in this repo |
| `skill-audit` | flags per skill: never says when, over token/line ceiling, ships code | optional, install separately |

## Prerequisites

The image copies `skills/` from this repo into `/opt/hermes/skills-seed` and the
`prepare` step copies it into every profile's skills directory on **every**
start, so `hermes-skill-audit` is already installed:

    /opt/data/skills/hermes-skill-audit/scripts/audit.py              # default profile
    /opt/data/profiles/<profile>/skills/hermes-skill-audit/scripts/audit.py

`python3` in the image (3.14) has no `tiktoken`, so the audit prints
`Token counts: ESTIMATED from character count`. That estimate is low — it
undercounts the skills that are actually over the ceiling. To get measured
counts, run the script with an interpreter that can import `tiktoken`
(install it into the Hermes venv with
`uv pip install --python /opt/data/hermes/.venv/bin/python tiktoken`); the
header then reads `Token counts: MEASURED with tiktoken o200k_base`.

Never present an estimate as a measurement: check the header line first.

## Run it inside the pod

Point the script at the skills directory with `HERMES_SKILLS_DIR` (it overrides
the profile path logic):

    # release `hermes` -> deployment hermes-hermes-void, container `hermes`
    POD=$(kubectl -n hermes-agent get pod -l app.kubernetes.io/component=agent \
      -o jsonpath='{.items[0].metadata.name}')

    # summary: counts, duplicates, stale, tracked
    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      env HERMES_SKILLS_DIR=/opt/data/skills \
      python3 /opt/data/skills/hermes-skill-audit/scripts/audit.py --summary

    # full report (skills by category, duplicates, stale, recommendations)
    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      env HERMES_SKILLS_DIR=/opt/data/skills \
      python3 /opt/data/skills/hermes-skill-audit/scripts/audit.py

    # measured token counts (needs tiktoken in the interpreter)
    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      env HERMES_SKILLS_DIR=/opt/data/skills \
      /opt/data/hermes/.venv/bin/python \
      /opt/data/skills/hermes-skill-audit/scripts/audit.py --summary

For a named profile use `/opt/data/profiles/<profile>/skills` as the value of
`HERMES_SKILLS_DIR`.

Options: `--summary`, `--json`, `--export FILE`, `--dry-run`, `--fix`,
`--record NAME`, `--validate "NAME" "DESCRIPTION" "tag1,tag2"`.

`--fix` moves candidates to `<skills dir>/../skills-archive/`. Do **not** run it
blind: the duplicate heuristic flags families of related skills (a tool and its
review variant, two providers of the same capability, a monolithic skill and a
CI pipeline for it) that must not be merged. Review the pairs by hand first.

Usage data comes from Hermes' own `.usage.json` (`use_count` / `last_used_at`)
in the skills directory, so "never used" means no recorded load in this profile
— treat it as a hint, not proof, and keep skills that are clearly domain work.

## The second audit (`skill-audit`)

Optional, and it needs the script on disk. With the skill installed under the
skills directory, run it against the same path:

    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      /opt/data/hermes/.venv/bin/python \
      /opt/data/skills/skill-audit/scripts/audit.py /opt/data/skills

It prints one row per skill (`SKILL LINES TOKENS DEFECTS`) and four totals:
skills that never say when to run, skills over the 5,000-token ceiling, skills
that ship runnable code, and skills that already use a `references/` folder,
plus the index cost (`Loaded on EVERY message`). Without `tiktoken` it says so
in the header; with it the counts are measured.

Flag meanings:

- `NEVER SAYS WHEN` — the description says what the skill is, not when to use
  it. Only names and descriptions load at startup, so this is the line that
  decides whether the skill ever fires. It is a text match, so it produces false
  negatives and positives: read the flagged descriptions before rewriting.
- `OVER TOKEN CEILING` / `OVER LINE CEILING` — body is over 5,000 tokens or 500
  lines. Move branch-specific material into `references/` and leave a pointer.
- `SHIPS CODE (n)` — the skill folder carries `n` executable files. Read them
  before letting the skill run again.
- `NAME TOO LONG` / `DESC TOO LONG` — over the 64 / 1,024 character limits.

## Turning a skill off (and back on)

Disabling keeps the file and removes the index line — it is not deletion:

    # in the pod, for the default profile (HERMES_HOME=/opt/data is already set)
    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      hermes config set skills.disabled '["nano-pdf","openhue","remotion"]'

    # check what took
    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      hermes config get skills.disabled

`config set` may print `'skills.disabled' is not a recognized config key — it was
saved anyway`: the list is still written and the runtime reads it; confirm with
`config get` and by counting skills in a new session.

A named profile has its own config:

    kubectl -n hermes-agent exec "$POD" -c hermes -- \
      hermes -p <profile> config set skills.disabled '["skill-a"]'

Turn a set back on by re-setting the list without those names (or `"[]"` to
clear it). The gateway reads the disabled list when it builds the skills index,
so a **new** session sees the change; an already-running session keeps the list
it started with.

`hermes-agent` cannot be disabled (it is an essential skill and is dropped from
the list by the runtime).

## Suggested order of work

1. Descriptions that never say when — one line each, cheapest fix, and it is the
   only defect that changes whether a skill fires at all. Keep the trigger in
   the first ~57 characters (`Use when <concrete trigger>. <what it does>.`).
2. Skills nobody recognizes or has loaded in a month — disable, do not delete.
3. Skills that ship code — open the scripts before running them again.
4. Bodies over the ceiling — move detail into `references/`.

After any change, re-run the audit and compare the counters (number of
`NEVER SAYS WHEN`, index cost, skill count) — the counter moving is the only
proof the edit landed.

## Adding or changing a shipped skill

Edit the file under `skills/` in this repo and bump the image: the seed copies
it into every profile on each start and **overwrites** the names the image owns,
leaving the rest of the directory alone (`bootstrap.installSkills`). Quick test
without a rebuild:

    kubectl -n hermes-agent cp skills/<name> "$POD":/opt/data/skills/<name> -c hermes
    kubectl -n hermes-agent exec "$POD" -c hermes -- hermes skills list

The index line has to reach the model to count as installed — prove it end to
end by asking the agent to quote the description of the skill by name.

## Docker Compose

Same layout: the data volume holds `/opt/data/skills` (default profile) and
`/opt/data/profiles/<profile>/skills`; the audit script is seeded there by the
`prepare` service. Run it the same way with `docker compose exec`:

    docker compose exec hermes env HERMES_SKILLS_DIR=/opt/data/skills \
      python3 /opt/data/skills/hermes-skill-audit/scripts/audit.py --summary

    docker compose exec hermes hermes config set \
      skills.disabled '["nano-pdf","openhue"]'
