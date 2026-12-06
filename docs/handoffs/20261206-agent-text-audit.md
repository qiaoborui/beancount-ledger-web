# 20261206-agent-text-audit

- Task: `20261206-agent-text-audit`
- Status: active (PR not opened yet)
- Last updated: 2026-12-06 +08:00
- Branch: `codex/agent-text-audit`

## Goal

Replace agent-facing prose with checks, then keep only the text a blinded
ablation shows to earn its context.

## Done

- `.github/scripts/repo-rules.py` (CI repository guards and `make verify`):
  cited paths exist, AGENTS.md byte budget (1000), handoff fields, English
  for every catalog string, Chinese UI literals present in the catalog
  (baseline `.github/ios-strings-baseline.json`, shrink-only), new server env
  vars documented in `.env.example` and `.env.selfhost.example`, no version
  change in `project.yml`.
- `privacy-guard.py`: added lines may not carry a real-looking email address.
- Removed `.agents/{rules,knowledge,config.yaml}` (stale: described a Next.js
  app and three files that no longer exist). AGENTS.md: 25 KB -> 366 B.

## Ablation (pre-registered, Sonnet 5.5 subjects, Opus 5.5 blinded judge)

Conditions differ only in instruction text: A full (15 files, 125 KB),
B domain-only (3 files, 27 KB), C minimal root (366 B). Two real tasks
(e7cf7a59 Gmail provider overrides, af69f40d transcript dropUserTurns), three
fresh isolated replicates each, orphan snapshot commits, hidden probe tests.

| Task | A | B | C |
| --- | --- | --- | --- |
| T1 scores | 7.9 7.9 7.9 | 8.2 8.2 7.9 | 7.9 7.9 7.9 |
| T2 scores | 10 10 10 | 10 10 10 | 10 10 10 |

Prune rule (keep larger set only if median beats smaller by >= 2): B and A
both fail; C's text wins. Every run passed every hidden probe and got judge 2/2.

Observed: 8/9 T1 runs left a real card issuer address in docs/tests and 7/9
missed `.env.example` in every condition -> now `privacy-guard` email check
and `repo-rules` env-examples check (replayed: they flag those runs). B text
made 2/3 T1 runs add a `需要发版` line to a server-only change (wrong). A and C
runs wrote handoff notes for finished trivial tasks; B runs did not.

## Remaining

1. Maintainer decision: keep `.agents/skills/ios-release/SKILL.md` and
   `docs/agents/README.md` for now; no eval task exercised releases or the
   squad. Run a separate ablation on a real release task and apply the same
   prune rule.
2. Product runtime skills under `.agents/skills` (shipped by
   `docker/Dockerfile` to the Bub agent) are out of scope; consider moving
   them under `agent/`.
3. Scrub existing real-looking addresses the new email check would flag in
   new lines (a GCP service account with a project ID, a gmail.com address).
4. `make verify`, open a draft PR (paths are agent-risk: maintainer merges).
