# 20261204-assistant-iap

- Status: active (purchase back on, see Update 2)
- Last updated: 2026-12-05 +08:00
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

## Update 2026-12-05: purchase switched off (temporary)

The Paid Apps Agreement is not in effect yet, so the App Store cannot sell the
products. `LedgerAssistantAccess.purchasesEnabled` (a Swift constant, `false`)
is the master switch. Off: the assistant is open to everyone (own key included,
as before the purchase) and every purchase entry is hidden (更多 card, locked
page, unlock card, 助手设置 entries, the buttons to the purchase page after a
spent allowance). The purchase page, the products, `LedgerAssistantStore` and
the tests are kept; the relay's free allowance logic is unchanged. Debug
simulator builds turn it on with `LEDGER_TEST_PURCHASES=1`
(`assistant-unlock.e2e.ts` and `builtin-model.e2e.ts` set it);
`assistant-open.e2e.ts` and `LedgerAssistantAccessTests` cover the switch off.

To bring the purchase back: when the Paid Apps Agreement is in effect and the
three products are submitted, set `purchasesSwitch` in `LedgerAssistantAccess`
to `true`, then release.

## Update 2 2026-12-05: purchase back on

TestFlight showed 试用中 right after a purchase and 恢复购买 found nothing:
the entitlement list StoreKit gives was still empty. `LedgerAssistantStore` now
also counts the transaction just bought and each product's latest transaction,
and says so when a purchase failed Apple's check (PR 835). `purchasesSwitch` is
`true` again, released as v0.2.7. Debug simulator builds force the switch with
`LEDGER_TEST_PURCHASES=1` or `=0`; `assistant-open.e2e.ts` uses `0`.
