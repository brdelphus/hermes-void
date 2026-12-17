---
name: hermes-skill-audit
description: >
  Audit & optimize Hermes Agent skills — detect duplicates, estimate token waste,
  track usage, auto-cleanup, and pre-creation validation.
version: 0.6.0
author: zhangluka
license: MIT
triggers:
  - audit skills
  - check skills
  - skill usage
  - token waste
  - duplicate skills
  - clean up skills
  - optimize skills
  - skill report
  - 审计 skills
  - 清理 skills
  - 检查重复
  - token 浪费
metadata:
  hermes:
    tags: [hermes, skills, audit, optimization, tokens, cleanup]
    related_skills: [hermes-agent]
---

# Hermes Skill Audit

Audit your installed Hermes skills to reduce token waste and keep your skill library lean.

## When to Load

- User asks to audit, check, or optimize skills
- User mentions token waste or duplicate skills
- User wants a skill usage report
- Before creating new skills (validate first)
- Periodic maintenance requests

## Quick Start

Run the audit script via terminal:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py [options]
```

## Agent Workflow

### 1. Full Audit Report

When user asks for a general audit or skill report:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py
```

Returns: Complete report with skills by category, duplicates, stale skills, and recommendations.

### 2. Quick Summary

When user wants a brief overview:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --summary
```

Returns: One-line summary with counts.

### 3. Check for Duplicates

When user asks about duplicate or overlapping skills:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py
```

Look for "POTENTIAL DUPLICATES" section in output.

### 4. Find Stale Skills

When user asks which skills are unused or stale:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py
```

Look for "STALE / LOW-VALUE" section in output.

### 5. Auto-Cleanup

When user wants to clean up duplicates and stale skills:

**Preview first (dry run):**
```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --dry-run
```

**Execute cleanup:**
```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --fix
```

Archived skills move to `~/.hermes/skills-archive/`.

### 6. Validate New Skill

Before creating a new skill, check if similar ones exist:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --validate "skill-name" "description" "tag1,tag2"
```

Returns: Validation result with conflicts, warnings, and token impact.

### 7. Record Skill Usage

When a skill is loaded/used, record it:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --record <skill-name>
```

### 8. Export Report

Save audit report to file:

```bash
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --export report.txt
python3 ~/.hermes/skills/hermes-skill-audit/scripts/audit.py --json --export report.json
```

## Configuration

Edit `scripts/audit.py` to adjust:

- `SIMILARITY_THRESHOLD` (default: 0.6) — duplicate detection sensitivity
- `TOKENS_PER_CHAR` (default: 0.25) — token estimation ratio
- `STALE_DAYS` (default: 30) — days without use to be considered stale

## Path resolution and behavior

The script follows the Hermes layout and can target a named profile:

```python
PROFILE = os.environ.get("HERMES_PROFILE")
base = Path.home() / ".hermes" / "profiles" / PROFILE if PROFILE else Path.home() / ".hermes"
HERMES_SKILLS_DIR = base / "skills"      # or HERMES_SKILLS_DIR env override
USAGE_FILE        = base / "skill-usage.json"
ARCHIVE_DIR       = base / "skills-archive"
```

- Built-in skills are excluded from the scan: `skills/.bundled_manifest`
  (`name:hash` lines) is loaded and any skill named there is skipped. Audit,
  duplicate and stale checks only consider installed skills.
- Usage tracking reads Hermes' `.usage.json` (fields `use_count`,
  `last_used_at`, archived entries skipped); `normalize_usage_data()` maps the
  format and `Tracked` in the summary reflects real use.
- `--fix` archives to `<profile>/skills-archive/`, outside the skills directory,
  so archived skills are not rescanned.

### Known pitfalls

- The duplicate heuristic has known FALSE POSITIVES: companion skills from the
  same family (e.g. paired review/lint skills), different tools/providers that
  look similar, and ops-vs-troubleshooting pairs with unique sections. Never run
  `--fix` without reviewing each pair manually — auto-archiving a family member
  breaks the workflow it belongs to.
- A skill with `last_used_at: null` was never loaded; counting it as stale is
  expected, not a bug.
- A report that only names the defect is half a diagnosis: for every flagged
  skill include the file path, the current `description` text and the per-flag
  action. For symlinked skills print the ORIGIN path, not the link (editing
  through a link writes into another agent's tree). Fix one at a time and
  confirm first — "fix everything" is not authorization to rewrite twenty
  descriptions.
- `TOKENS_PER_CHAR = 0.25` underestimates, and it underestimates right at the
  limit: measured against a real tree with tiktoken, char-based estimates
  flagged about half as many over-limit skills as the tokenizer did. Measure
  with tiktoken when available and never print an estimate without labeling it
  as an estimate.
- A SKILL.md near the 100,000-char cap cannot be patched at all (validation is
  on final size and rolls everything back). Measure `len(open(...).read())`
  (chars, not bytes), move large sections to `references/` first leaving a
  3-6 line summary plus pointer, then edit.
- Reference audit in three cheap checks: (1) ORPHANS — file exists in
  `references/` and is never mentioned in SKILL.md (invisible content; add a
  `## References` index); (2) BROKEN — cited but missing; (3) DUPLICATES —
  8-word shingles with more than ~7% normalized overlap between files is a
  merge candidate. A SKILL.md section vs its references usually scores <=1%:
  they are complementary, not duplicates.
- Audit FACTS, not only structure: grep SKILL.md and `references/` for claims
  the world has invalidated (package/image names, "private", "not published",
  versions, paths). Fix is prose with the date, not deletion — the reader needs
  to know what used to be true.

## Output Formats

- **Text** (default): Human-readable report with emoji indicators
- **JSON**: Use `--json` flag for programmatic use

## Installation

```bash
git clone https://github.com/zhangluka/hermes-skill-audit ~/.hermes/skills/hermes-skill-audit
```

## Version History

- v0.1 — Basic audit: list skills, estimate tokens, detect duplicates
- v0.2 — Usage tracking integration
- v0.3 — `--fix` flag for auto-cleanup
- v0.4 — Pre-creation validation hook
- v0.5 — Advanced reporting (JSON, export)
- v0.6 — Natural language triggers for Agent integration

## Contributing

This is a community tool. PRs welcome.

## License

MIT
