# 20261204-assistant-iap

- Status: active
- Last updated: 2026-12-04 21:30 +08:00
- Branch: `codex/assistant-unlock-iap`

## Goal

Rework the in-app purchase: every feature except the AI assistant stays free
forever; only the assistant is paid.

## Decisions

- 买断 (non-consumable `com.qiaoborui.ledger.assistant.lifetime`): the assistant
  with the user's own API key. Not a relay pro product: no built-in allowance.
- 订阅 (existing `com.qiaoborui.ledger.pro.monthly` / `.yearly`): the same plus
  the monthly built-in allowance through the relay (`RELAY_PRO_PRODUCTS`
  unchanged). A subscriber needs no 买断.
- No purchase: the relay's free allowance is the trial on the built-in model;
  an own key (or custom endpoint) needs a purchase. Saved keys are kept.
- Prices come from StoreKit only. `Supporting/Ledger.storekit` carries the
  placeholders (买断 68, 月付 12, 年付 98, zh_CN / CHN).
- One purchase page (BeanPilot 助手) opened from a card at the top of 更多, the
  locked assistant page, a spent allowance, and 助手设置 → 模型与密钥.
- Sideloaded builds have no In-App Purchase and are gated the same way.
- Every gate reads `LedgerAssistantAccess` (`checking` is open so a paying
  user never sees a lock flash at launch).

## State

Code, unit tests (`LedgerAssistantAccessTests`), e2e (`assistant-unlock.e2e.ts`,
`builtin-model.e2e.ts`) and FEATURE_PARITY are in the branch. Test hook: debug
simulator builds read `LEDGER_TEST_ASSISTANT_ACCESS=lifetime|subscribed`; tests
that use `LEDGER_TEST_AGENT_KEY` set it.

## Next

- App Store Connect (maintainer): create the non-consumable product id above
  with its price, localizations, review screenshot and notes; update the
  subscriptions' names and descriptions for the new benefits.
- Release needed once merged: 重做内购，助手改为付费解锁.
