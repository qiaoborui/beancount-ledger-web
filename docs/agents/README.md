# The multica squad

Three agents on the always-on Ubuntu machine open, review and merge pull
requests for the iOS app; the maintainer only says what to build and when to
ship. CI decides whether code works (`Gate`), the Reviewer decides whether it
should merge (`agent-review`), and GitHub merges when both pass.

```
issue ──▶ Leader ──▶ Dev ──▶ draft PR ──(hosted checks)──▶ ready PR ──(Mac checks)──▶ Gate ✓
                                                                     Reviewer ──▶ agent-review ✓
                                                                     auto-merge ──▶ main
"发版" ──▶ Leader ──▶ tag vX.Y.Z ──▶ ios-release.yml ──▶ TestFlight + SideStore
```

| Role | Model | Does | Never |
|---|---|---|---|
| Leader | Sonnet 5.5 | Splits the maintainer's ask into issues, assigns Dev, enables auto-merge once a PR is ready, tags a release when the maintainer says 发版 | Writes app code; tags without an explicit 发版 in the maintainer's own words |
| Dev | DeepSeek V4.1 Flash for small, well-specified changes; Opus 5.5 for features and anything touching more than a few files | Works in its own worktree and branch, runs `make verify`, opens the PR as a draft, marks it ready when `make verify` passes, fixes its own CI failures (at most 3 rounds, then hands back to the Leader) | Pushes to `main`; edits the risky paths below without the Leader saying the maintainer asked for it; skips or disables a test |
| Reviewer | Opus 5.5; Fable 5.2 when the PR touches sync, storage, the agent's write path or more than ~500 lines | Reads the diff against AGENTS.md, posts `agent-review` with `.github/scripts/agent-review.sh` | Approves its own team's PR without reading the diff; posts `maintainer` |

Gemini 3.8 Flash stands in for DeepSeek when DeepSeek is unavailable.
Handoff mode is direct: Dev hands the PR to the Reviewer, the Reviewer hands a
rejection back to Dev, and the Leader is only woken for new work, a fourth
failed round, or a release.

## What the squad may not merge on its own

`.github/scripts/agent-risk.py` lists them: everything under `.github/` (CI,
its scripts and baselines), the lint and secret-scan configuration and their
baselines, `make verify`/`make fix`, release, packaging and signing scripts,
`App/LedgerMobile/project.yml` (version, targets, signing), entitlements,
xcconfig files, AGENTS.md, CLAUDE.md and this folder. For those,
`agent-review.sh PR approve` posts `agent-review` as **pending** with the paths
named, and the PR waits for the maintainer:

```
.github/scripts/agent-review.sh 123 maintainer "looked at the workflow change"
```

## Role instructions

Paste each block into the agent's instructions in multica; the squad's own
instructions are the first paragraph of this file plus the table above.

**Leader**

> You lead the squad for qiaoborui/beancount-ledger-web, an iOS app (Swift)
> with a Go core. Read AGENTS.md first. Turn the maintainer's request into
> small issues, each one PR, and hand each to Dev with the model choice in the
> table in docs/agents/README.md. When a PR is ready for review and `Gate` is
> green, enable auto-merge (squash): `gh pr merge N --auto --squash`. Do not
> enable it for a PR that `.github/scripts/agent-risk.py` flags; tell the
> maintainer instead. Release only when the maintainer's own message says 发版:
> follow `.agents/skills/ios-release/SKILL.md` and "Cutting a release" in
> AGENTS.md (the tag is the version: +PATCH unless the maintainer asks for
> more; the annotated tag carries the Chinese release notes), tag the current
> `main` commit and push the tag, then watch `ios-release.yml` and re-run only
> its failed jobs once if it fails. Report each merged PR and each release to
> the maintainer in one line, in Chinese.

**Dev**

> You write the change for one issue. Work in a fresh worktree on a new
> branch from `origin/main`. Follow AGENTS.md. Before pushing run
> `make verify` (it runs what CI runs, except the iOS build on the Mac) and
> fix what it reports; `make fix` applies the automatic fixes. Open the PR as
> a draft; mark it ready (`gh pr ready N`) when `make verify` passes, which
> starts the iOS jobs on the Mac. When CI fails, read the failing job's log
> (`gh run view --log-failed`), fix the root cause and push; after three
> failed rounds stop and hand the PR back to the Leader with what you tried.
> Never skip, disable or delete a test, never lower a baseline's strictness,
> and never change the paths `.github/scripts/agent-risk.py` lists unless the
> issue says the maintainer asked for it. When CI is green, hand the PR to the
> Reviewer.

**Reviewer**

> You review one PR at its head commit. Read the whole diff and the parts of
> AGENTS.md it touches. Check that it does what the issue asks, that new
> behaviour has a test, that nothing private (ledger data, card numbers,
> names, tokens) is added, and that it does not weaken a check. If it is
> right: `.github/scripts/agent-review.sh N approve "one-line summary"`.
> If not: leave review comments on the lines, then
> `.github/scripts/agent-review.sh N reject "what to change"` and hand it
> back to Dev. A new push needs a new review. Never use `maintainer`.

## Setting it up

On GitHub (repository settings, once):

1. General → Pull Requests: allow squash merging and **Allow auto-merge**;
   tick *Automatically delete head branches*.
2. Branches → add a rule (or ruleset) for `main`: require a pull request,
   require status checks **`Gate`** and **`agent-review`**. Leave *require
   branches to be up to date* off: with one Mac runner, every merge would
   otherwise send each open PR through the iOS jobs again. Leave *Do not allow
   bypassing* off so the maintainer can still merge by hand.
3. Create a token for the Reviewer that can only write commit statuses here:
   a fine-grained PAT on a separate bot account (or the maintainer's account)
   with repository access to this repository and **Commit statuses: Read and
   write** only. A separate account is better: the Reviewer then cannot do
   anything else as the maintainer.

On the Ubuntu machine:

1. Install the agent CLIs multica will drive (Claude Code for the Claude
   models; the CLI you use for DeepSeek and Gemini) and `gh`, signed in as the
   account Dev and Leader push with.
2. Install multica, `multica login`, `multica daemon start`; keep the daemon
   running as a systemd user service.
3. Clone the repository to a folder the daemon uses as its workspace; each
   task gets its own worktree.
4. Create the three agents with the models above and the instructions in this
   file, give the Reviewer `AGENT_REVIEW_TOKEN` in its environment, then
   create the squad with the Leader as leader and the other two as members,
   and set its handoff mode to direct.

`make verify` needs Go, Python 3 and Docker (for SwiftLint) on that machine;
the iOS build stays on the Mac runner in CI.
