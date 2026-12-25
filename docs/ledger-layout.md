# Ledger layout

The app expects `LEDGER_ROOT` to point to a Beancount ledger directory.

Minimum structure:

```text
main.bean
accounts.bean
commodities.bean
prices.bean
transactions/
```

Example `main.bean`:

```beancount
option "title" "My Beancount Ledger"
option "operating_currency" "CNY"
option "booking_method" "FIFO"

include "commodities.bean"
include "accounts.bean"
include "prices.bean"
include "transactions/2026.bean"
```

Accounts are loaded from `accounts.bean`. AI-generated entries are validated against active accounts from this file.

Transactions can be organized however you prefer as long as they are included from `main.bean`. New Web writes append to `transactions/YYYY/MM.bean`; importing a statement also links its generated `.bean` file from that month.

## Agent skills

The iOS assistant loads instructions on demand, so only their names and one-line descriptions are in its prompt. It owns the set through `create_skill`, `update_skill` and `delete_skill` — no shell, no CLI, just those tools — and the files live in the ledger, so a skill is shared through Git with the user's other devices:

```text
skills/october-close/SKILL.md
```

A `SKILL.md` starts with frontmatter and is followed by Markdown steps:

```markdown
---
name: october-close
description: 月底对账，先补空白再对上账单
---

1. 先看这个月有没有空白天。
2. 再用上传的账单对账。
```

The name is lowercase letters, digits and hyphens and replaces a built-in skill of the same name. Editing a built-in skill copies it into `skills/` first, so the shipped three (`alipay-bill-import`, `wechat-bill-import`, `beancount-bookkeeping`) are editable too. Deleting a built-in leaves its text behind with `deleted: true` in the frontmatter: the app skips it, every device that syncs the ledger skips it, and removing that line brings it back. Steps should only use the assistant's own tools (file tools, `bean_check`, `reconcile_attachment`, `archive_statement`); a ledger has no shell or network for it to call.

## Categories and tags

Use expense accounts to describe what was purchased, and Beancount tags to describe the context or event. For example, a train ticket and hotel stay keep their specific categories while sharing trip tags:

```beancount
2026-02-10 * "Railway" "Train ticket" #travel #trip-2026-hokkaido
  Expenses:Transport:Public        368.00 CNY
  Assets:Bank:Checking            -368.00 CNY

2026-02-12 * "Hotel" "Two nights" #travel #trip-2026-hokkaido
  Expenses:Accommodation:Hotel     520.00 CNY
  Liabilities:CreditCard          -520.00 CNY
```

This keeps category reports useful across every trip while tags can answer questions about one journey or all travel. Tags written through the app use ASCII letters, numbers, underscores, and hyphens. Import Review can add or remove tags before commit, and the transaction list can add tags to up to 200 selected transactions in one atomic write.

## Events

The app's 事件 page shows every tag with transactions as an event. A tag needs no entry of its own; a name, dates or 长期标签 (a lasting tag, not an event) set in the app is kept in `events.bean`, which other Beancount tools read as plain `custom` directives:

```beancount
2026-02-10 custom "event" "trip-2026-hokkaido"
  name: "北海道"
  start: 2026-02-10
  end: 2026-02-16
```

A lasting tag has `kind: "tag"` instead of dates.

## Rates and prices

The app's 汇率与价格 page (Settings) writes `price` directives to a file per year, `prices/YYYY.bean` (under `beanpilot/` in a ledger with its own layout), and includes it:

```beancount
2026-12-24 price USD 7.0449 CNY
```

Exchange rates come from [Frankfurter](https://frankfurter.dev/) with the date the source gives them; stock and fund prices are typed in. A fetched rate that any ledger file already has for that day is not written again, so a script can keep maintaining `prices.bean`. When two devices both updated a year file, sync merges it price by price. Keep notes and hand-written lines out of these files: the app does not change one that holds anything else.

## Budgets

The app's 预算 page keeps monthly budgets in `budgets.bean`, as the directives Fava reads:

```beancount
2026-02-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
```

A budget holds from its month on, until a later one for the same account; an amount of 0 ends it. It covers the account's subcategories, except those with a budget of their own. Budgets written by hand in another file count too, and changing one in the app replaces it there. Only `"monthly"` budgets on `Expenses:` accounts are read.

## Attachments

The app's 附件 page lists Beancount `document` directives. A file added there is stored under its account, and the directive goes to that month's transaction file:

```text
documents/Expenses/Accommodation/Hotel/2026-02-12.booking.pdf
```

```beancount
2026-02-12 document Expenses:Accommodation:Hotel "../../documents/Expenses/Accommodation/Hotel/2026-02-12.booking.pdf" #trip-2026-hokkaido ^doc-20260212-1
```

The link ties a document to the transaction that carries the same one, and the tag to its event. The page also lists files under `documents/` with no directive, and directives whose file is missing.
