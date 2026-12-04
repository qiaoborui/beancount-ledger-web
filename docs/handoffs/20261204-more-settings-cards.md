# 20261204-more-settings-cards

- Status: active
- Last updated: 2026-12-04 18:30 +08:00
- Branch: `codex/more-settings-cards`
- PR: https://github.com/qiaoborui/beancount-ledger-web/pull/828 (draft)

## Goal

Redesign the iOS 更多 page and 助手设置 page without row hairlines, strictly
following the approved web prototype: cards grouped by space, icon wells,
controls that act in place. 更多 becomes customizable (常用 pins, drag
reorder, hide, restore default); 周报 / 月报 is no longer a full-width item.

## Decisions

- Layout stored on device (`ledger.more.layout` in UserDefaults), not synced.
- 概览/交易/账户 still appear only when not tabs; 搜索 only when not beside the
  tab bar; 周报 only on local ledgers; Linux only with the engine.
- Default 常用: 收支, 投资, 导入, 搜索.
- Card tones: white with a soft shadow in light, #151517 in dark
  (`LedgerCardPalette`), matching the prototype.
- Existing accessibility identifiers (`more-*`, `ledger-agent-*`,
  `ai-consent-revoke`) are kept on tiles and rows.

Follow-up (maintainer): 模型与密钥 redesigned in the same card style (current
model card, provider chips, model card, key card, favorites card; the
built-in model's allowance and subscription as cards). 更多's 编辑 moved from
the top bar to the page's last line, with 完成 also beside 常用 while editing.
Run only the new e2e file for this work, not the whole suite.

## Changes

- `Sources/LedgerMoreLayout.swift` (portable model) + `Tests/LedgerMoreLayoutTests.swift`.
- `Sources/LedgerCardSurfaces.swift`: shared card primitives.
- `Sources/MoreView.swift`: new page with edit mode.
- `Sources/LedgerAgentSettingsView.swift`: new root and 模型与密钥; other sub-pages unchanged.
- `Sources/LedgerSubscriptionView.swift`: allowance and subscription as cards.
- `e2e/tests/more-customize.e2e.ts`: new e2e (`SHOTS_DIR` saves screenshots).
- `Package.swift`, `Localizable.xcstrings` (English added).

## Validation

- `swift test --filter LedgerMoreLayoutTests`: pass.
- `bash e2e/run-ios.sh tests/more-customize.e2e.ts` on iPhone 18 Pro: pass.
- `make verify`: pass except privacy guard flagging an unrelated untracked file.
- e2e files using 更多 (accounts-more, ledger-search, ledger-browse, reports, ledger-edit, overview, linux-download, local-ledger): 55/55 pass.

## Next

Watch the PR: CI Gate and review. Dark mode checked on the simulator.
