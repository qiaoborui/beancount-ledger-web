# 20261203-app-store-launch

- Status: active
- Last updated: 2026-12-03 23:45 (+08:00)
- Plan: `docs/plans/20261203-app-store-launch.md`; relay: `docs/ai-relay.md`

## Goal

Ship the iOS app on the App Store (overseas storefronts first) with a built-in
model (DeepSeek official API through our relay) sold as a subscription with a
monthly allowance. Keep every feature (built-in Linux stays, made an on-demand
download). Beancount stays (GPL), repo stays public.

Approved by the maintainer for this run: work autonomously, test locally first,
merge own PRs with admin bypass without waiting for review.

## Done

- #799 plan doc; built-in Linux upstream now OpenMinis/ish-arm64 @ 5dfc962.
- #800 `server/cmd/ledger-ai-relay` (StoreKit JWS check, HMAC tokens, monthly
  allowance, DeepSeek proxy) and the `builtin` provider in `server/mobileagent`.

## In progress (branch `codex/builtin-ai-iap`)

- Go: `builtinSession` exchanges the App's credential (relay, device id, JWS)
  for a cached relay token.
- iOS: `LedgerBuiltinModel.swift`, `LedgerSubscriptionStore.swift` (StoreKit 2),
  `LedgerSubscriptionView.swift` (allowance, subscribe, restore, terms/privacy),
  `LEDGER_AI_RELAY_URL` build setting -> Info `LedgerAIRelayURL`,
  `Supporting/Ledger.storekit`, e2e `tests/builtin-model.e2e.ts`.

## Remaining, in order

1. Quota-exceeded answer offers the subscription page.
2. First-use AI consent screen (Guideline 5.1.2(i)).
3. PrivacyInfo.xcprivacy for app, widgets, share extension.
4. Built-in Linux as an opt-in download (rootfs + ShellBox source in a public
   release; needs the maintainer's OK before publishing assets).
5. Release packaging passes LEDGER_AI_RELAY_URL; deploy the relay (needs a
   DeepSeek key and a host from the maintainer); App Store Connect products
   `com.qiaoborui.ledger.pro.monthly` / `.yearly`.
6. App name, store listing, screenshots, review notes.

## Validation

See each PR body. Not tested: real DeepSeek (no key available to the agent),
real App Store purchases.
