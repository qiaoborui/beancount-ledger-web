# 20261203-app-store-launch

- Status: active
- Last updated: 2026-12-04 01:30 (+08:00)
- Plan: `docs/plans/20261203-app-store-launch.md`; relay: `docs/ai-relay.md`

## Goal

Ship the iOS app on the App Store (overseas storefronts first) with a built-in
model (DeepSeek official API through our relay) sold as a subscription with a
monthly allowance. Keep every feature (built-in Linux stays, made an on-demand
download). Beancount stays (GPL), repo stays public.

Approved by the maintainer for this run: work autonomously, test locally first,
merge own PRs with admin bypass without waiting for review.

## Done (all merged to main)

#799–#814; the plan's progress table lists each. In short: relay with
StoreKit, Postgres, per-address brake and App Attest; App built-in model,
StoreKit 2 subscription, AI consent, privacy manifests and policy, Linux
on-demand download, sample ledger, simplified welcome page, English for every
string, first store screenshots, quieter notification prompt.

## Remaining, in order

1. Maintainer: `docs/app-store-submission.md` (agreements, name, subscription
   products, DeepSeek key, relay deploy, `LEDGER_AI_RELAY_URL`, TestFlight).
2. On a real device with the TestFlight build: confirm App Attest returns a
   grant (relay logs), then set `RELAY_ATTEST_REQUIRED=true`.
3. 13-inch iPad screenshots (`e2e/tests/store-screenshots.e2e.ts` with an iPad
   simulator).
4. Optional: first-steps checklist, opt-in funnel counts, Foundation Models for
   quick entry.

## Validation

Each PR body lists its local checks (Go tests, swift test, Xcode app tests in
a clean worktree, simulator e2e). Not tested: real DeepSeek, real App Store
purchases, App Attest on a device, a deployed relay.
