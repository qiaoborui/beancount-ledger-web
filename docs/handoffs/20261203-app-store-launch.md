# 20261203-app-store-launch

- Status: active
- Last updated: 2026-12-04 00:40 (+08:00)
- Plan: `docs/plans/20261203-app-store-launch.md`; relay: `docs/ai-relay.md`

## Goal

Ship the iOS app on the App Store (overseas storefronts first) with a built-in
model (DeepSeek official API through our relay) sold as a subscription with a
monthly allowance. Keep every feature (built-in Linux stays, made an on-demand
download). Beancount stays (GPL), repo stays public.

Approved by the maintainer for this run: work autonomously, test locally first,
merge own PRs with admin bypass without waiting for review.

## Done (all merged to main)

- #799 plan; #800 relay + builtin provider; #801 App builtin model + StoreKit 2
  subscription; #802 AI consent + privacy manifests; #803 Linux on-demand
  download; #804 release packaging passes LEDGER_AI_RELAY_URL; #805 relay
  Postgres spend store; #806 free-session brake per address; #807 sample ledger.
- This branch (`codex/app-store-docs`): `docs/app-store-submission.md`,
  `docs/privacy-ios.md` (linked from the app), install id shown on the
  subscription page.

## Remaining, in order

1. Maintainer: everything in `docs/app-store-submission.md` (agreements,
   name, subscription products, DeepSeek key, relay deploy, repo variable).
2. App Attest on the relay's `/v1/session`.
3. Welcome page as three entries and an 高级 section for BQL/files/Git;
   first-steps checklist; optional anonymous funnel counts.

## Validation

Each PR body lists its local checks (Go tests, swift test, Xcode app tests in
a clean worktree, simulator e2e). Not tested: real DeepSeek, real App Store
purchases, a deployed relay.
