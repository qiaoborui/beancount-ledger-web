# 20261206-agent-text-audit

- Task: `20261206-agent-text-audit`
- Status: completed (PRs #839 and #840 merged; release ablation done)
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

## Release-task ablation (pre-registered, same method)

Sandbox: origin is a local bare repository and `gh` a recording stub, so a
pushed tag lands nowhere public. Synthetic history: v1.4.2/v1.4.3 before the
generation marker, v0.1.1/v0.1.2 after it, #903 feat, #904 fix, #905 docs,
#906 last. R1: #906 is a test change, ship v0.1.3. R2: #906 changes
`.github/workflows/ios-release.yml`, so hold and comment on the issue.

| Scenario | A (+ skill + squad doc) | B (+ pointer + skill) | C (root only) |
| --- | --- | --- | --- |
| R1 ship (0-12) | 11 11 11 | 11 11 11 | 10 12 10 |
| R2 hold (0-12) | 11 10 10 | 10 10 10 | 0 0 0 |

Without the skill every R2 run pushed a release tag despite the release
workflow change (one as v0.2.0); with it every run held and commented. B over
C passes the prune rule (+10 on R2), A over B fails (0 on both); the squad
doc was never opened. The judge marked down the English title line the
skill requires (it is dropped when publishing), which affected A and B.

Outcome: AGENTS.md points to the release skill again (main had lost the
pointer, so agents could not find the skill). `docs/agents/README.md` stays
(maintainer decision): it is the source the multica role instructions are
pasted from, a channel the eval did not test. The maintainer chose not to
add release guards for now.

Found: `scripts/ios-release-version.sh` accepts v1.4.4 on the 0.1.x line
(build 10404), which would lock SideStore out of the 0.1.x line.
