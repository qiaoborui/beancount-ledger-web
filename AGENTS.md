# Agent Instructions

Beancount Ledger Web: a native iOS app (`App/LedgerMobile/`, the shipped
product) on a Go engine (`server/`), plus a self-hosted web client and server.
The rules below are the ones no check can enforce. Everything mechanical lives
in `make verify` (`scripts/verify.sh`, `.github/scripts/repo-rules.py`, the
privacy guard, lints and baselines); its failure messages say how to fix them.

## Data and privacy

- This repository is public. Real ledgers, bills, card numbers, account names,
  personal addresses and the like belong in the private ledger the server reads
  through `LEDGER_ROOT`; runtime state belongs under `RUNTIME_DIR`. Use
  `examples/` ledgers and invented values (`example.com`) in code, tests and
  docs. The privacy guard catches files and card numbers, not a real person's
  or institution's identifiers in prose: that part is on you.
- Financial writes are manual-first: preview, validate (`bean-check`), then
  append, keeping rollback intact. The one exception is the iOS assistant's
  write policy (助手设置 → 写入账本): a change that passes validation is written
  at once as a revertible commit; file deletions, large removals, deleting a
  ledger, conflicts and failed checks still stop for confirmation.
- Sensitive values stay hidden until the password or passkey unlock allows them.
- Reuse the existing parsers, ledger writers, time-range, cache and analytics
  helpers instead of adding parallel ones.

## Releases

- A release is an annotated `v<MAJOR>.<MINOR>.<PATCH>` tag; pushing it
  publishes. Follow `.agents/skills/ios-release/SKILL.md`, which also says when
  the tag may be pushed without asking the maintainer. Never move or delete a
  tag; fix a broken release with a higher one.
- Pull requests never bump the version (the check rejects it). When a merged
  change should ship, say so in the PR body: `需要发版：新增 <capability>`.
- `App/LedgerMobile/FEATURE_PARITY.md` records what the app implements. Update
  it in the change that ships or removes a capability; never list planned work.

## Workflow

- Work on a focused `codex/` branch and open a small pull request (Graphite
  stacks for dependent work). Put the validation you ran in the PR body. Open
  work in progress as a draft; marking it ready runs the iOS jobs. Afterwards
  check the PR's mergeability and resolve conflicts.
- Before pushing run `make fix` and `make verify` (`AREA=all` for everything;
  `VERIFY_IOS_APP=1` adds the Xcode builds on a Mac). CI does not check
  `web/`, `agent/` or the self-hosted stack: run `pnpm run typecheck` and
  `pnpm run test` in `web/`, `uv run pytest` in `agent/`, `go test ./...` in
  `server/` yourself.
- A change to app behaviour adds or updates its e2e test in `e2e/tests/`
  (see `e2e/README.md`); pull requests only run the e2e files they change.
- Changes to the paths `.github/scripts/agent-risk.py` lists (CI, baselines,
  release and signing, these instructions) wait for the maintainer.
  Baselines only shrink: fix new warnings rather than recording them.
- Don't start a local dev server unless asked. Never reset, check out or revert
  changes you did not make.
- Integration tests that need hosted storage or a database use the public demo
  ledger and preview database, never the private production ledger.

## Handoffs

Before a context reset, a session switch or stopping with unfinished work,
save a handoff under one task ID (`20260921-context-budget`):

- `docs/handoffs/<task-id>.md`, committed: goal, decisions, branch and
  revision, done and remaining steps, validation run, next action. Public:
  no private paths, infrastructure or ledger data.
- `agent-handoffs/<task-id>.md` under `git rev-parse --git-common-dir`, never
  committed: machine paths, uncommitted work, running processes.

At the start of a session, check both for a matching active task and compare
it with the live branch and PR state before acting.
