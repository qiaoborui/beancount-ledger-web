# Agent Instructions

This repository is the public application repository for Beancount Ledger Web,
a self-hosted personal finance app built from a Go API/static server and a Vite
/ React 19 web client. It contains application code, safe example ledgers,
documentation, deployment assets, helper scripts, and project agent skills.
Real financial data belongs in a separate private ledger repository configured
through `LEDGER_ROOT`.

## Repository Model

- This repo is public application code: `web/`, `server/`, `examples/`,
  `docs/`, `docker/`, `scripts/`, `.github/`, and `.agents/`.
- A private ledger repo stores `main.bean`, account files, transaction files,
  imports, prices, budgets, and any real financial data.
- The server reads the private ledger through `LEDGER_ROOT`.
- Runtime-only state belongs under `RUNTIME_DIR` and must not be committed.
  This includes passkey stores, notification state, web push subscriptions, and
  write locks.
- Local and CI-safe ledgers live under `examples/`; use them for development,
  tests, docs, and previews.

## Project Shape

- `web/` is the Vite / React 19 app. Scripts are defined in
  `web/package.json`: `pnpm run typecheck`, `pnpm run test`, and
  `pnpm run build`.
- `web/src/components/ledger/` contains the main product UI: pages, mobile
  sheets, modals, notification center, transaction list, command palette,
  import/reconcile flows, and shared ledger UI.
- `web/src/components/ledger/hooks/` contains client-side ledger data,
  mutations, auth, git status, privacy, network, route memory,
  pull-to-refresh, swipe, theme, toast, and web push hooks.
- `web/src/lib/` contains browser/client helpers such as schemas, money,
  time ranges, routing, fetch, and IndexedDB cache.
- `server/` is the Go API and static-file server. The module path and Go
  version live in `server/go.mod`.
- `server/cmd/ledger-web/` builds the server binary.
- `server/internal/app/` contains ledger APIs, auth, WebAuthn/passkey, web
  push, AI parse/chat, imports, notifications, Git operations, cache,
  scheduler, Beancount parsing, and safe ledger writing helpers.
- `examples/minimal-ledger/`, `examples/chinese-personal-ledger/`, and
  `examples/preview-ledger/` are safe sample ledgers.
- `scripts/` contains generic ledger helper scripts and deployment/install
  scripts. They must read external ledger paths from environment/config rather
  than assuming real data lives in this repo.
- `docs/` contains privacy, ledger layout, self-hosting, backend architecture,
  and Ubuntu server deployment documentation.
- `docker/` contains container/deployment examples.
- `.github/workflows/ci.yml` runs the iOS app's checks for the areas a pull
  request touches; see Validation. `.github/workflows/ios-release.yml` packages and
  publishes the iOS app when a release tag is pushed.
- `.agents/` contains Agent4MD config, durable rules, project knowledge, and
  domain skills.

## iOS App Version

The iOS app is the shipped product. A release is declared by one thing only: an
annotated Git tag `v<MAJOR>.<MINOR>.<PATCH>` on the commit to ship.

- The **version** (`CFBundleShortVersionString`) is the tag's version.
- The **build number** (`CFBundleVersion`) is derived from it as
  `MAJOR*10000 + MINOR*100 + PATCH` (v1.4.3 → 10403), so a newer release always
  carries a higher build, which SideStore and AltStore require to offer it as an
  update. MINOR and PATCH stay below 100.

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in
`App/LedgerMobile/project.yml` are local development values only. Packaging
overrides them for the app, Widget, and Share targets and never writes them back.
Feature, fix, documentation, test, and CI PRs leave them alone, and there are no
version-bump or "record build" PRs. Merging never releases anything; state in the
PR body that a release is needed (`需要发版：新增 <capability>`) so it is not
forgotten.

### The agent squad

A multica squad (Leader, Dev-Flash, Dev, Reviewer) opens, reviews and
auto-merges pull requests; `docs/agents/README.md` holds its roles, rules and setup. Branch
protection requires `Gate` and the `agent-review` status, which
`.github/scripts/agent-review.sh` posts. Changes to the paths
`.github/scripts/agent-risk.py` lists (CI, lint and baselines, release and
signing, the app version, agent instructions) never merge without the
maintainer.

### Cutting a release

Follow `.agents/skills/ios-release/SKILL.md` for the full runbook: choosing
the version, writing the notes, checking the release conditions, watching the
run, verifying the source, and recovering from a failed run.

A merged batch ships without a confirmation step. Tag the `main` commit to ship
and push the tag in the same run when both hold:

- a completed `ci.yml` run for that commit is green, so its `Gate` is green: the
  pre-release manual run on `main` from Validation, or a green nightly run. A
  pull request's `Gate` checked that PR's tree, not `main`.
- no PR merged since the previous tag was flagged by
  `.github/scripts/agent-risk.py` for a change to release, signing or workflow
  paths.

Otherwise post the version and the release notes in the issue that asked for
the release, @ the maintainer, and stop.

```bash
git tag -a --cleanup=whitespace v<version> -F notes.md
git push origin v<version>
```

- +PATCH by default, whether the batch adds capabilities or only fixes, so
  releases go 1.4.1 → 1.4.2 → 1.4.3; +MINOR only when the maintainer asks for
  one to mark a milestone.
- The tag message carries the release notes. Its first line is a title and is
  dropped; the rest is written in Chinese for users, one line per change with
  its PR number. A line that is exactly `---` ends the part shown in SideStore.
  `--cleanup=whitespace` keeps `## ` headings, which `git tag` otherwise strips
  as comments.
- The push runs `.github/workflows/ios-release.yml`, which packages the IPA on
  the Mac runner, uploads it to the `v<version>` release of the public
  `beancount-ledger-releases` repository, and adds it to `sidestore/source.json`
  there. Pushing a tag publishes.
- The repository variable `LEDGER_AI_RELAY_URL` (an https base URL ending in
  `/v1`) is the 内置模型 relay both packages are built against
  (`docs/ai-relay.md`); unset, builds leave the 内置 provider out.
- When the repository variable `TESTFLIGHT_UPLOAD` is `true`, the same push also
  runs the `testflight` job: `scripts/build-ios-team-signed.sh --testflight`
  archives with the paid team (`LEDGER_TEAM_ID` in `project.yml`) and uploads
  the same version and build to App Store Connect for TestFlight (internal
  and external testing). It needs the secrets `ASC_KEY_ID`, `ASC_ISSUER_ID` and
  `ASC_PRIVATE_KEY` (an Admin key) and no certificate on the runner: the
  archive is unsigned with ad-hoc entitlement signatures, and the export signs
  it in the cloud. The runner user's login keychain is locked without a console
  login, so anything that signs with a local identity fails there with
  `errSecInternalComponent`. A failed upload is retried with "Re-run failed
  jobs" on the tag's run, without a new tag.

Manual fallback: from a checkout of the tag, run
`bash scripts/build-ios-ipa.sh --private-local <new-dir>` and then
`python3 scripts/publish-sidestore-release.py --public <ipa> --notes <body.md>`,
with `--dry-run` first. That script publishes its notes file as-is, so pass the
body without the title line or anything after `---`. `build-ios-ipa.sh` refuses a commit without a release tag
or with a tag that is not the newest one.

Other rules:

- Never move or delete a tag. A broken release is fixed by a new, higher tag.
- Tags are compared as version numbers, not by commit date, so tagging an older
  commit cannot move the shipped version backwards.
- A release generation restarts numbering: `scripts/ios-release-generation`
  marks the commit where a new line starts. Only tags on that commit or a
  descendant count as "newest", so the next release can sit below the previous
  line's versions. The file was added on 2026-11-19, when public numbering
  restarted at 0.1.1 after the 1.4.x tags. Delete it to compare every tag again.
  Build numbers restart with the line, so anything published in the previous
  line must no longer be installed by the same source.
- `FEATURE_PARITY.md` next to the Xcode project records what the app actually
  implements. Update it in the same change that ships or removes a capability.
  Do not list planned work as if it were available.

## Development Workflow

- For new feature development, create a focused branch first and open a pull
  request. Use the `codex/` branch prefix by default unless the user asks for a
  different naming convention.
- Keep PRs small and focused. Include validation results in the PR body when
  creating or updating a PR.
- After completing feature work, make sure a pull request exists. After opening
  or updating a PR, check the PR status, mergeability, and conflict state; if
  conflicts are reported, resolve them before handing the work back.
- Merging to `main` builds and deploys nothing. The only workflows are `ci.yml`
  and `ios-release.yml`, which runs only for a pushed release tag. Do not add
  deployment or image-publishing workflows back without an explicit request.
- When several dependent features must land serially, use Graphite stacked PRs
  instead of mixing the work into one large branch.
- Avoid starting the local dev server by default. Prefer static checks, tests,
  and builds unless the user explicitly asks for local runtime testing.
- Preserve unrelated worktree changes. Never reset, checkout, or revert user
  changes unless explicitly requested.

## Durable Progress and Handoff

- Do not rely on chat history, a context summary, or a `tape.handoff` anchor
  alone to preserve task progress. Save a concise handoff to disk before a
  context reset, window/session switch, planned interruption, or final handoff
  with unfinished work. Checkpoint after meaningful milestones as well.
- Use two layers with the same unique task ID, such as
  `20260921-context-budget`:
  - **Shared project handoff:** `docs/handoffs/<task-id>.md`, tracked by Git.
    Record sanitized goals, decisions, progress, remaining steps, and validation
    so an agent in another clone can resume. Use repository-relative paths.
  - **Local checkpoint:** `agent-handoffs/<task-id>.md` under the directory
    returned by `git rev-parse --path-format=absolute --git-common-dir`.
    Record machine-specific paths, uncommitted work, temporary processes, and
    internal remote maintenance or backup locations here, not in shared notes.
    This location is shared by linked worktrees but is not synced by Git.
    Create it when needed; do not assume `.git` is a directory.
- Save frequent checkpoints locally. Before cross-machine handoff or submitting
  a meaningful milestone, update the sanitized shared handoff alongside the
  relevant code changes. Do not copy local notes wholesale into the public repo.
  A handoff file is not a backup of a diff: preserve the actual worktree too.
- A cross-machine handoff requires the relevant code and shared note to be
  committed and pushed to the intended branch through the normal approved
  workflow. Record the branch and code revision covered by the note; do not try
  to embed the note's own containing commit hash. If work remains uncommitted or
  unpushed, explicitly say it is local-only and not ready in another clone.
  These rules do not authorize pushing unrelated changes or private data.
- At the start of a new session, inspect `docs/handoffs/` and the local checkpoint
  directory for relevant active or blocked tasks. If several tasks could match
  the user's request, clarify which one to resume. If a note is missing or
  inaccessible, say so; do not invent prior progress.
- Each task handoff must let an agent without chat history understand:
  - Task ID, status (`active`, `blocked`, or `completed`), and last-updated time
    with timezone.
  - User goal, acceptance criteria, scope, and approved decisions or limits.
  - Branch, code revision, and PR link if one exists. Keep absolute worktree
    paths in the local checkpoint only.
  - Completed work, in-progress work, and remaining steps in execution order.
  - Changed files and whether work is committed/pushed; local checkpoints also
    distinguish task edits from pre-existing or unrelated uncommitted changes.
  - Validation commands, results, revision/state tested, and what was not tested.
  - Blockers, failed attempts, open questions, and the next concrete action.
  - For remote operations, keep internal targets, deployed revisions, verification
    details, and backup/rollback locations in the local checkpoint; shared notes
    contain only project-relevant information safe for public disclosure.
- Update only the relevant task notes; never overwrite another task's progress.
  Write updates to a temporary file in the same directory and atomically rename
  it into place. Keep notes concise and current, not transcripts or raw logs.
  Mark completed tasks explicitly in each existing layer to avoid repeated work.
- Before resuming, compare notes with current Git status, diffs, branch/HEAD,
  and relevant remote service or PR state. Neither layer overrides live evidence;
  resolve stale or conflicting notes before acting. Notes are checkpoints, not
  authorization for destructive actions. Preserve unrelated changes and
  revalidate stale results.
- In the user-facing handoff and any `tape.handoff` summary, include the task ID,
  note location(s), current status, and next step. Give the shared path and branch
  when available. In replies, refer to local notes as
  `$GIT_COMMON_DIR/agent-handoffs/<task-id>.md` rather than exposing absolute
  machine paths; resolve `GIT_COMMON_DIR` with the Git command above.
  A new clone does not contain local checkpoints; transfer any necessary local
  context only after sanitization through an approved private channel.
- Never store secrets, real ledger entries, or sensitive tool output in either
  layer. Before committing shared notes, review them for private paths, internal
  infrastructure details, and other sensitive metadata. Local checkpoints must
  never be committed to this public repository.

## Safety Rules

- Do not commit private ledger data, `.env*` secrets, runtime state, passkey
  stores, web push subscription stores, notification stores, imported bill
  files, or generated private-ledger artifacts.
- Keep private-ledger paths outside this repo. Root-level `main.bean`,
  `accounts.bean`, `budgets.bean`, `commodities.bean`, `prices.bean`,
  `transactions/`, `imports/`, and `ledgers/` are ignored for this reason.
- Keep financial writes manual-first: preview, validate, then append. The iOS
  ledger assistant is the one exception: under 助手设置 → 写入账本 it writes a
  change that passes validation at once, as a revertible commit, keeping the
  file deletions and large removals for a confirmation; deleting a ledger, a
  conflict or a failed check still stops. Other write paths are unchanged.
- Use existing Beancount parsers, ledger writers, analytics helpers, caches,
  schemas, and path helpers before introducing new parsing or write logic.
- Use `bean-check` validation paths where ledger writes are involved, and keep
  rollback behavior intact.
- Sensitive values must remain hidden until password or passkey unlock paths
  allow access.
- The iOS app ships in Simplified Chinese and English. After adding or changing
  UI strings, run `bash scripts/sync-ios-strings.sh` (command-line builds do
  not update `Localizable.xcstrings`) and add the English for every string it
  lists.
- For UI work, follow the existing mobile-first product patterns in
  `web/src/components/ledger/` before adding new abstractions.
- Keep changes narrowly scoped to the requested behavior.

## Validation

CI serves the iOS app, the shipped product. Before pushing, run from the
repository root:

```bash
make fix      # automatic fixes (gofmt) on the changed files
make verify   # the CI checks of the areas this change touches
```

`make verify` (`scripts/verify.sh`) maps the changed files (commits since the
merge base with `origin/main`, plus uncommitted and untracked files) to CI areas
with the same planner CI uses, runs those checks with the same scripts, and
prints one PASS / FAIL / SKIP line per check. `make verify AREA=all` checks every
area. Xcode builds need a Mac: elsewhere they are skipped and left to CI, and on
a Mac `VERIFY_IOS_APP=1` runs them too.

The web client, the Bub agent and the self-hosted stack are not checked by CI;
for changes there, run their own checks by hand (`pnpm run typecheck` and
`pnpm run test` in `web/`, `uv run pytest` in `agent/`, `go test ./...` in
`server/`).

Each CI job is one area, and `.github/scripts/plan-components.sh` maps a pull
request's changed paths to areas (its test is
`.github/scripts/test_plan_components.py`):

| Changed path | Jobs |
|---|---|
| any file | Repository guards |
| Swift files under `App/LedgerMobile/` (`Sources/`, `Tests/`, `UITests/`, `WidgetExtension/`, `WidgetTests/`, `ShareExtension/`); `.swiftlint.yml` and its baseline | Swift lint (plus the jobs below) |
| `server/` code that LedgerCore compiles (`mobile*/`, most of `internal/`) | LedgerCore (Go), iOS app |
| `server/` Go tests; `examples/` | LedgerCore (Go) |
| `server/cmd/`, `internal/httpservice/`, `internal/logging/`, `internal/automation/` | Repository guards only |
| `App/LedgerMobile/Runtime/` | iOS Beancount runtime, LedgerCore (Go), iOS app |
| `App/LedgerMobile/Package.swift`, and the `Sources/` files it lists | iOS core (those files also iOS app) |
| `App/LedgerMobile/Tests/` | iOS core, iOS app |
| `App/LedgerMobile/project.yml` | iOS app, iOS widgets |
| other `Sources/`, and `Resources/`, `Supporting/`, `ShareExtension/`, `UITests/`, `Linux/` under `App/LedgerMobile/` | iOS app |
| `WidgetExtension/`, `WidgetTests/` under `App/LedgerMobile/`, and the shared files the widget targets list in `project.yml` | iOS widgets |
| Markdown and `Screenshots/` under `App/` | Repository guards only |
| other `App/` | iOS core |
| the app's framework and build-phase scripts under `scripts/` | iOS app |
| IPA packaging and SideStore publishing scripts | Release tooling |
| `.github/workflows/`, the planner and its test | every job except iOS UI tests |
| `e2e/` (Markdown aside), `.github/scripts/e2e-select.sh` | iOS e2e (the changed test files, or all) |
| `web/`, `agent/`, `.agents/`, `docker/`, docs and anything unmatched | Repository guards only |

Repository guards run on every pull request. `.github/scripts/privacy-guard.py`
fails when a change adds a ledger or bill file outside `examples/`, a number that
passes the Luhn check as a bank card number would, or a personal home directory
path; a line that must keep one carries `privacy-guard: allow`. gitleaks scans
the pull request's commits for secrets with `.gitleaks.toml`. LedgerCore (Go)
tests exactly the packages `.github/scripts/ledgercore-packages.sh` lists: the
ones gomobile compiles into the app.

Swift lint runs SwiftLint 0.59.1 (`.github/scripts/swift-lint.sh`, the official
Docker image on Linux, the portable build on a Mac) with `.swiftlint.yml`: a
small set of rules that catch crashes, leaks and logic mistakes, plus no
`print` in shipped code. Every violation fails except those recorded in
`.swiftlint-baseline.json`, which predate the check. iOS app and iOS widgets
also fail when a Swift file the pull request changes has more compiler warnings
than `.github/ios-warnings-baseline.json` allows it (a file it does not list
may have none; `.github/scripts/ios-warnings.py`). Both baselines only shrink:
fix new violations and warnings instead of adding them, and leave pull requests
that grow a baseline or change `.swiftlint.yml` to the maintainer. To refresh
the baselines after cleaning code up, run
`gh workflow run ci.yml --ref <branch> -f record_baselines=true` and commit the
`swiftlint-baseline` and `ios-warnings-*` artifacts it uploads (for a file both
schemes compile, keep the larger warning count).

A manual run checks every area, and so does the nightly run on `main` (03:00
Singapore time): it builds the iOS jobs from scratch, runs every e2e test, the
XCUITest UI tests and the GitHub write performance gate, which pull requests
skip. A draft pull
request runs only the hosted checks (repository guards, Swift lint, LedgerCore,
runtime, release tooling); marking it ready for review runs the iOS jobs on the
Mac, so open work in progress as a draft and mark it ready when it should be
merged. `Gate` is the required status check: it
passes only when every planned job succeeded and every other job was skipped.
When a new directory needs CI, add it to the planner and its test in the same
change. The iOS jobs run on the self-hosted Mac runner, one at a time, and
select their Xcode through `.github/scripts/select-xcode.sh`. A new push to a
pull request cancels the run of the previous push. The iOS jobs keep their build
products on the runner, in `ledger-ci-cache` beside the workspace: SwiftPM's
build directory, Xcode's DerivedData per scheme, and the LedgerCore and Beancount
frameworks, which are rebuilt only when their inputs change. A manual run on
`main` discards them and builds from scratch, and so does any manual run with
`-f clean=true`; use that when a failure looks like a stale cache. iOS core runs
`swift test` in `App/LedgerMobile` on the portable core, but Package.swift
leaves out the app's UI layer, widgets and share extension. iOS app and iOS
widgets compile those with `.github/scripts/ios-app-check.sh`: iOS app builds
the LedgerMobile scheme for a simulator and runs `LedgerMobileTests`, and iOS
widgets builds the LedgerWidgets scheme and runs `LedgerWidgetsTests`.

The app's UI behaviour is tested by the e2e tests in `e2e/` (see its README):
iOS e2e builds the app and drives it on a simulator. A pull request runs the
test files under `e2e/tests/` it adds or changes, and all of them when it
changes a file they share (`.github/scripts/e2e-select.sh`); a pull request
that changes no e2e test file but plans the job (the pipeline, the shared
check script) runs the `smoke` set. A pull request that changes app code and
no e2e file runs none, so add or update the e2e test of the behaviour you
change. Nightly and manual runs run every e2e test; `e2e_only` narrows a
manual run to the files it lists, or to `smoke`, the pre-release set tagged
`smoke` in the tests (the overview's tab and search navigation, the accounts
and 更多 pages at accessibility sizes, and a local ledger restarting without
placeholder cards). Before a release, run
`gh workflow run ci.yml --ref main -f e2e_only=smoke`, or leave `e2e_only`
empty to run every e2e test.

The XCUITest classes left in `App/LedgerMobile/UITests/` cover what e2e
cannot: iPad layouts, cold launches from a link into the test sandbox, and the
screenshot generators. They are flaky under load, so pull requests only
compile them; nightly runs them, and a manual run with `ui_tests` checked
(`gh workflow run ci.yml --ref <branch> -f ui_tests=true`). A run skips
`BalancedScreenshotTests`, `BalancedStreamAScreenshotTests` and
`AssistantScreenshotTests`, which capture screenshots instead of checking
behaviour; name a class in `ui_tests_only` to run it, and the run's
`ui-screenshots` artifact carries the PNGs it wrote. `ui_tests_only` narrows a
run to the classes or `Class/testMethod` entries it lists, separated by spaces
or commas and without the target prefix.

When an integration-level behavior depends on hosted infrastructure, GitHub API
ledger storage, the Postgres read model, or hosted runtime configuration, prefer
using the dedicated test/preview environment instead of production. The public
demo ledger repository and preview Supabase database may be used for agent-run
integration tests, write-path smoke tests, and deployment verification. Keep
test writes confined to that environment, document any mutations in the handoff,
and never point automated agent tests at the private production ledger unless
the user explicitly asks for it.

## Agent4MD Memory and Skills

The project-level Agent4MD entrypoint is this file. Supporting memory lives
under `.agents/`:

- `.agents/config.yaml` declares this entrypoint, validation commands,
  knowledge files, rule files, and the skills directory.
- `.agents/rules/project.md` contains durable project rules.
- `.agents/knowledge/project.md` contains project context that agents can load
  as needed.
- `.agents/skills/alipay-bill-import/` supports Alipay CSV bill imports.
- `.agents/skills/wechat-bill-import/` supports WeChat Pay XLSX bill imports.
- `.agents/skills/beancount-bookkeeping/` supports manual-first bookkeeping
  drafts and appends.
- `.agents/skills/beancount-insights/` supports read-only ledger analysis.
- `.agents/skills/ios-release/` is the step-by-step runbook for cutting,
  verifying, and recovering an iOS release.
- `.agents/skills/telegram-ledger-agent/` supports Telegram-facing ledger
  flows.

When a task matches one of these skills, read that skill's `SKILL.md` and use
its workflow. Keep context small by loading only the referenced files needed for
the current task.
