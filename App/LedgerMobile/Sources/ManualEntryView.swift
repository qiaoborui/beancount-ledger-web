import SwiftUI

/// 记一笔: an amount, the account it leaves and the one it goes to. The raised
/// half of the 从 → 到 well is the one the choices below set; which accounts
/// they offer is what makes the entry an expense, income or a transfer.
struct ManualEntryView: View {
    @EnvironmentObject private var session: LedgerSession

    let isNew: Bool
    let accounts: [LedgerAccount]
    let commodities: [String]
    /// Orders the accounts. It stays what the page opened with, so history
    /// read later never moves a choice; `history` is the latest.
    let ranking: ManualEntryHistory
    let history: ManualEntryHistory
    @Binding var draft: ManualEntryDraft
    @Binding var details: ManualEntryDetails
    @Binding var errorMessage: String?
    let saving: Bool
    let onCancel: () -> Void
    let onSave: () -> Void
    let onShowPostings: () -> Void

    private enum Target: Identifiable, Equatable {
        case side(divided: Bool)
        case item(Int)

        var id: String {
            switch self {
            case let .side(divided): divided ? "divided" : "whole"
            case let .item(index): "item-\(index)"
            }
        }
    }

    /// Whether the choices set the side that can be split: the category, or
    /// where a transfer goes.
    @State private var choosesDivided = true
    /// The split item the keypad edits; nil edits the total.
    @State private var activeItem: Int?
    @State private var picker: Target?
    @State private var datePresented = false
    @State private var tagsPresented = false
    @State private var editingText = false
    @State private var field: LedgerUIEntryFields.Field?

    var body: some View {
        LedgerUIEntryPage(bar: LedgerUIEntryPart("bar", bar), parts: parts, foot: foot, enabled: !saving, errorMessage: $errorMessage)
            .sheet(item: $picker) { accountPicker($0) }
            .sheet(isPresented: $datePresented) { ManualEntryDateSheet(date: $details.date) }
            .sheet(isPresented: $tagsPresented) { ManualEntryTagSheet(tags: $details.tags, known: history.tags) }
            // A complaint about the entry is out of date once it changes.
            .onChange(of: draft) { errorMessage = nil }
            .onChange(of: details) { errorMessage = nil }
            // Moving from one field to the other never says nil.
            .onChange(of: field) { old, new in if old != nil, new == nil { endText() } }
    }

    private var parts: [LedgerUIEntryPart] {
        var parts = [LedgerUIEntryPart("amount", amount), draft.isSplit ? LedgerUIEntryPart("split", splitWell) : LedgerUIEntryPart("flow", flowWell)]
        if editingText {
            parts.append(LedgerUIEntryPart("text", textFields))
            let lines = suggestions
            if !lines.isEmpty { parts.append(LedgerUIEntryPart("suggestions", LedgerUIEntrySuggestions(lines: lines, pick: LedgerUIFormAction { use($0) }))) }
        } else if !draft.isSplit {
            parts.append(choices)
        }
        return parts
    }

    private var foot: [LedgerUIEntryPart] {
        if editingText {
            return [LedgerUIEntryPart("done", LedgerUIEntryButton(id: "manual-entry-note-done", title: String(localized: "完成"),
                                                                 tap: LedgerUIFormAction { endText() }))]
        }
        return [LedgerUIEntryPart("chips", LedgerUIEntryChips(chips: chips)),
                LedgerUIEntryPart("keypad", LedgerUIEntryKeypad(title: actionTitle, saving: saving, press: LedgerUIFormAction { press($0) }))]
    }

    // MARK: Top bar

    private var bar: LedgerUIEntryBar {
        LedgerUIEntryBar(
            kind: draft.kind, label: isNew ? String(localized: "记一笔") : String(localized: "编辑交易"),
            lines: [
                LedgerUIEntryMenuLine(id: "manual-entry-postings", title: String(localized: "分录与元数据"), symbol: "list.bullet.rectangle",
                                      tap: LedgerUIFormAction { endText(); onShowPostings() }),
                draft.isSplit
                    ? LedgerUIEntryMenuLine(id: "manual-entry-menu-merge", title: String(localized: "合并为一项"), symbol: "arrow.triangle.merge",
                                            tap: LedgerUIFormAction { merge() })
                    : LedgerUIEntryMenuLine(id: "manual-entry-menu-split", title: String(localized: "拆成几项"), symbol: "arrow.triangle.branch",
                                            tap: LedgerUIFormAction { split() }),
            ],
            close: LedgerUIFormAction { onCancel() }, select: LedgerUIFormAction { select($0) })
    }

    // MARK: Amount

    private var amount: LedgerUIEntryAmount {
        LedgerUIEntryAmount(
            symbol: ManualEntryDefaults.currencySymbol(draft.currency), digits: Self.minus(draft.total.displayText),
            token: draft.total.value == 0 ? .edge : draft.kind == .income ? .income : .ink,
            caret: !editingText && activeItem == nil,
            spoken: String(localized: "金额 \(draft.total.displayText) \(draft.currency)"),
            currency: draft.currency, currencies: currencies,
            result: draft.total.isCalculationPending ? "= " + Self.minus(ExactBookkeepingAmount.text(draft.total.value)) : nil,
            tap: LedgerUIFormAction {
                endText()
                activeItem = nil
            },
            pick: LedgerUIFormAction { draft.currency = $0 })
    }

    private var currencies: [String] {
        var list = ["CNY", "USD", "EUR", "HKD", "JPY", "GBP"]
        for code in commodities + [draft.currency] where !code.isEmpty && !list.contains(code) { list.append(code) }
        return list
    }

    // MARK: From and to

    /// Income comes from its category; the other kinds go to theirs.
    private var dividedIsFrom: Bool { draft.kind == .income }

    private var flowWell: LedgerUIFlowWell {
        LedgerUIFlowWell(from: side(divided: dividedIsFrom), to: side(divided: !dividedIsFrom), swaps: draft.kind == .transfer,
                         choose: LedgerUIFormAction { goes in choose(divided: goes != dividedIsFrom) },
                         swap: LedgerUIFormAction { swapSides() })
    }

    private func side(divided: Bool) -> LedgerUIFlowWell.Side {
        let account = divided ? draft.dividedAccount : draft.wholeAccount
        return .init(name: account.isEmpty ? nil : Self.label(account, in: accounts),
                     caption: caption(for: account, receiving: divided != dividedIsFrom),
                     selected: !editingText && choosesDivided == divided)
    }

    private func choose(divided: Bool) {
        LedgerFeedback.selection()
        endText()
        choosesDivided = divided
    }

    // MARK: Choices

    /// What a grid's last tile stands for.
    private static let everything = "manual-entry-all-"

    private var choices: LedgerUIEntryPart {
        if choosesDivided, let category = draft.kind.category {
            LedgerUIEntryPart("categories", categoryGrid(category))
        } else {
            LedgerUIEntryPart("accounts", accountGrid)
        }
    }

    private func categoryGrid(_ kind: CategoryKind) -> LedgerUIRoundChoices {
        let start = "manual-entry-category-"
        let choices = shown(category: kind, limit: 9).map { account in
            LedgerUIRoundChoices.Choice(id: start + account.account, title: account.label,
                                        symbol: LedgerCategoryList.icon(for: account, kind: kind),
                                        selected: account.account == draft.dividedAccount)
        }
        let all = LedgerUIRoundChoices.Choice(id: Self.everything + "categories", title: String(localized: "全部"), symbol: "ellipsis",
                                              spoken: String(localized: "全部分类"))
        return LedgerUIRoundChoices(choices: choices + [all], pick: LedgerUIFormAction { id in
            if id == all.id { picker = .side(divided: true) } else { draft.dividedAccount = String(id.dropFirst(start.count)) }
        })
    }

    private var accountGrid: LedgerUIAccountChoices {
        let start = "manual-entry-account-"
        let selected = choosesDivided ? draft.dividedAccount : draft.wholeAccount
        let choices = shown(selected: selected, limit: 5).map { account in
            LedgerUIAccountChoices.Choice(id: start + account.account, title: account.label, caption: balanceText(account.account),
                                          symbol: Self.symbol(account.account), selected: account.account == selected)
        }
        let all = LedgerUIAccountChoices.Choice(id: Self.everything + "accounts", title: String(localized: "全部账户"),
                                                caption: String(localized: "\(moneyAccounts.count) 个"), symbol: "ellipsis")
        return LedgerUIAccountChoices(choices: choices + [all], pick: LedgerUIFormAction { id in
            if id == all.id { picker = .side(divided: choosesDivided) } else { draft.pick(String(id.dropFirst(start.count)), dividedSide: choosesDivided) }
        })
    }

    // MARK: Split

    private var splitWell: LedgerUISplitWell {
        let last = draft.items.count - 1
        return LedgerUISplitWell(
            whole: splitLine("whole", draft.wholeAccount, caption: balanceText(draft.wholeAccount), amount: draft.total.value),
            items: draft.items.enumerated().map { index, item in
                let amount = draft.amount(ofItem: index)
                var line = splitLine(item.id.uuidString, item.account, caption: index == last ? String(localized: "自动补足余下的金额") : nil,
                                     amount: amount)
                if index == last { line.automatic = true } else { line.amount = Self.minus(item.keypad.displayText) }
                line.active = activeItem == index
                return line
            },
            itemsFirst: dividedIsFrom,
            pick: LedgerUIFormAction { index in picker = index.map { Target.item($0) } ?? .side(divided: false) },
            edit: LedgerUIFormAction { activeItem = $0 },
            remove: LedgerUIFormAction { index in
                LedgerFeedback.light()
                activeItem = nil
                draft.removeItem(index)
            },
            add: LedgerUIFormAction {
                LedgerFeedback.light()
                let index = draft.addItem()
                activeItem = index
                picker = .item(index)
            })
    }

    private func splitLine(_ id: String, _ account: String, caption: String?, amount: Decimal) -> LedgerUISplitWell.Line {
        LedgerUISplitWell.Line(id: id, symbol: account.isEmpty ? "plus" : symbol(account),
                               name: account.isEmpty ? String(localized: "选择去处") : Self.label(account, in: accounts),
                               caption: caption, amount: Self.minus(Self.amountText(amount)), negative: amount < 0)
    }

    // MARK: Payee, note, date, tags

    private var chips: [LedgerUIEntryChips.Chip] {
        let note = noteText
        var chips = [
            LedgerUIEntryChips.Chip(
                id: "manual-entry-note", symbol: "pencil",
                text: note ?? (draft.kind == .transfer ? String(localized: "备注") : String(localized: "商户、备注")), quiet: note == nil, fills: true,
                spoken: note.map { String(localized: "商户和备注，\($0)") } ?? String(localized: "填写商户和备注"),
                tap: LedgerUIFormAction { beginText() }),
            LedgerUIEntryChips.Chip(id: "manual-entry-date", symbol: "calendar", text: dateText, spoken: String(localized: "选择日期，当前\(dateText)"),
                                    tap: LedgerUIFormAction { datePresented = true }),
            LedgerUIEntryChips.Chip(
                id: "manual-entry-tags", symbol: "tag", text: details.tags.isEmpty ? nil : "\(details.tags.count)",
                spoken: details.tags.isEmpty ? String(localized: "添加标签") : String(localized: "标签：\(details.tags.joined(separator: "、"))"),
                tap: LedgerUIFormAction { tagsPresented = true }),
        ]
        if !draft.isSplit {
            chips.append(LedgerUIEntryChips.Chip(id: "manual-entry-split", symbol: "arrow.triangle.branch", spoken: String(localized: "拆成几项"),
                                                 tap: LedgerUIFormAction { split() }))
        }
        return chips
    }

    private var noteText: String? {
        let parts = [details.payee, details.narration].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var dateText: String {
        if Calendar.current.isDateInToday(details.date) { return String(localized: "今天") }
        if Calendar.current.isDateInYesterday(details.date) { return String(localized: "昨天") }
        return LedgerDateLabel.monthDay(details.date)
    }

    private var textFields: LedgerUIEntryFields {
        LedgerUIEntryFields(
            payeeTitle: draft.kind == .income ? String(localized: "付款方") : String(localized: "商户"),
            payee: details.payee, narration: details.narration, first: draft.kind == .transfer ? .narration : .payee,
            write: LedgerUIFormAction { edit in
                if edit.0 == .payee { details.payee = edit.1 } else { details.narration = edit.1 }
            },
            focus: LedgerUIFormAction { field = $0 }, done: LedgerUIFormAction { endText() })
    }

    private var suggestions: [LedgerUIEntrySuggestions.Line] {
        guard field == .payee, draft.kind != .transfer else { return [] }
        return found.map { merchant in
            LedgerUIEntrySuggestions.Line(
                id: merchant.payee, symbol: symbol(merchant.category), title: merchant.payee,
                detail: draft.isSplit ? nil
                    : String(localized: "带入：\(Self.label(merchant.category, in: accounts)) · \(Self.label(merchant.funding, in: accounts))"),
                aside: String(localized: "用过 \(merchant.count) 次"))
        }
    }

    private var found: [ManualEntryHistory.Merchant] {
        history.merchants(matching: details.payee, kind: draft.kind, limit: 4).filter { $0.payee != details.payee }
    }

    // MARK: Actions

    private var actionTitle: String {
        if currentKeypad.isCalculationPending { return "=" }
        if activeItem != nil { return String(localized: "下一项") }
        return isNew ? String(localized: "保存") : String(localized: "完成")
    }

    private var currentKeypad: ManualEntryKeypad {
        activeItem.flatMap { draft.items.indices.contains($0) ? draft.items[$0].keypad : nil } ?? draft.total
    }

    private func press(_ key: LedgerUIEntryKeypad.Key) {
        switch key {
        case let .digit(digit): editAmount { $0.appendDigit(digit) }
        case let .sign(sign): editAmount { $0.appendOperator(sign) }
        case .delete: editAmount { $0.deleteLast() }
        case .clear: editAmount { $0.clear() }
        case .action: act()
        }
    }

    private func editAmount(_ change: (inout ManualEntryKeypad) -> Void) {
        if let activeItem { draft.editItem(activeItem, change) } else { change(&draft.total) }
    }

    private func act() {
        if currentKeypad.isCalculationPending {
            LedgerFeedback.selection()
            editAmount { $0.evaluateToResult() }
        } else if let current = activeItem {
            LedgerFeedback.selection()
            // The last item is worked out, so after the one before it only
            // the accounts still missing are left to ask for.
            activeItem = current + 1 < draft.items.count - 1 ? current + 1 : nil
            if activeItem == nil, let missing = draft.items.firstIndex(where: \.account.isEmpty) { picker = .item(missing) }
        } else {
            LedgerFeedback.light()
            onSave()
        }
    }

    private func select(_ kind: ManualEntryKind) {
        LedgerFeedback.selection()
        errorMessage = nil
        activeItem = nil
        draft.select(kind)
        choosesDivided = true
    }

    private func swapSides() {
        LedgerFeedback.selection()
        (draft.source, draft.target) = (draft.target, draft.source)
    }

    private func split() {
        LedgerFeedback.selection()
        endText()
        draft.total.evaluateToResult()
        draft.split()
        // Without a total yet, that comes first.
        activeItem = draft.total.value > 0 ? 0 : nil
    }

    private func merge() {
        LedgerFeedback.selection()
        activeItem = nil
        draft.merge()
    }

    private func beginText() {
        errorMessage = nil
        editingText = true
    }

    private func endText() {
        guard editingText else { return }
        LedgerUI.endEditing()
        field = nil
        editingText = false
    }

    private func use(_ payee: String) {
        guard let merchant = found.first(where: { $0.payee == payee }) else { return }
        LedgerFeedback.selection()
        details.payee = merchant.payee
        if !draft.isSplit {
            let usable = Set(accounts.filter(\.active).map(\.account))
            if usable.contains(merchant.category) { draft.dividedAccount = merchant.category }
            if usable.contains(merchant.funding) { draft.wholeAccount = merchant.funding }
        }
        endText()
    }

    // MARK: Accounts

    static func holdsMoney(_ account: LedgerAccount) -> Bool {
        account.account.hasPrefix("Assets:") || account.account.hasPrefix("Liabilities:")
    }

    static func label(_ path: String, in accounts: [LedgerAccount]) -> String {
        accounts.first { $0.account == path }?.displayLabel ?? path.components(separatedBy: ":").last ?? path
    }

    static func amountText(_ amount: Decimal) -> String {
        amount.formatted(.number.grouping(.never).precision(.fractionLength(2...)).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// With the true minus sign.
    private static func minus(_ text: String) -> String { text.replacingOccurrences(of: "-", with: "−") }

    static func symbol(_ account: String) -> String {
        let path = account.lowercased()
        if path.contains("creditcard") || path.contains("credit") { return "creditcard" }
        if path.contains("bank") || path.contains("checking") || path.contains("saving") { return "building.columns" }
        if path.contains("cash") { return "banknote" }
        if path.contains("alipay") || path.contains("wechat") || path.contains("wallet") { return "iphone" }
        if path.contains("broker") || path.contains("invest") || path.contains("fund") { return "chart.line.uptrend.xyaxis" }
        if path.contains("receivable") || path.contains("payable") { return "person.2" }
        return "folder"
    }

    private func symbol(_ path: String) -> String {
        for kind in CategoryKind.allCases where path.hasPrefix(kind.rawValue + ":") {
            guard let account = accounts.first(where: { $0.account == path }) else {
                return outlineGlyph(LedgerCategoryList.icon(forAccount: path, kind: kind))
            }
            return outlineGlyph(LedgerCategoryList.icon(for: account, kind: kind))
        }
        return Self.symbol(path)
    }

    private var moneyAccounts: [LedgerAccount] { accounts.filter { $0.active && Self.holdsMoney($0) } }

    private func shown(category: CategoryKind, limit: Int) -> [LedgerAccount] {
        shown(accounts.filter { $0.active && $0.account.hasPrefix(category.rawValue + ":") },
              selected: draft.dividedAccount, limit: limit)
    }

    private func shown(selected: String, limit: Int) -> [LedgerAccount] {
        shown(moneyAccounts, selected: selected, limit: limit)
    }

    private func shown(_ all: [LedgerAccount], selected: String, limit: Int) -> [LedgerAccount] {
        ranking.shown(all, selected: accounts.first { $0.account == selected }, limit: limit)
    }

    // MARK: Captions

    private func money(_ amount: Decimal) -> String {
        MoneyText.format(minorUnits: NSDecimalNumber(decimal: abs(amount) * 100).intValue, currency: draft.currency)
    }

    /// The account's balance now, in the entry's currency; nil while amounts
    /// are hidden.
    private func balance(_ account: String) -> Decimal? {
        guard session.amountsVisible, let row = session.ledger?.accountBalances.first(where: {
            $0.account == account && $0.currency == draft.currency
        }) else { return nil }
        return Decimal(row.amount) / 100
    }

    private func balanceText(_ account: String) -> String? {
        guard let balance = balance(account) else { return nil }
        if account.hasPrefix("Liabilities:"), balance < 0 { return String(localized: "欠 \(money(balance))") }
        return (balance < 0 ? "−" : "") + money(balance)
    }

    /// Under a side's name: this month's total of a category, or the account's
    /// balance once this entry is in.
    private func caption(for account: String, receiving: Bool) -> String? {
        guard !account.isEmpty else { return nil }
        if account.hasPrefix("Expenses:") || account.hasPrefix("Income:") {
            guard session.amountsVisible, session.selectedRange == LedgerDateRange.current(.month),
                  let change = session.ledger?.accountBalances.first(where: {
                      $0.account == account && $0.currency == draft.currency
                  })?.periodChange else { return nil }
            return String(localized: "本月 \(money(Decimal(change) / 100))")
        }
        guard isNew, draft.total.value > 0, let now = balance(account) else { return balanceText(account) }
        let after = now + (receiving ? 1 : -1) * draft.total.value
        if account.hasPrefix("Liabilities:"), after <= 0 {
            return after == 0 ? String(localized: "还清") : String(localized: "记后欠 \(money(after))")
        }
        return String(localized: "记后 \((after < 0 ? "−" : "") + money(after))")
    }

    // MARK: Picker

    private func accountPicker(_ target: Target) -> some View {
        let category = draft.kind.category
        let categories = category.map { kind in accounts.filter { $0.account.hasPrefix(kind.rawValue + ":") } } ?? []
        let money = accounts.filter(Self.holdsMoney)
        let title: String
        let choices: [LedgerAccount]
        switch target {
        case .side(divided: true) where category != nil:
            title = category == .income ? String(localized: "选择收入分类") : String(localized: "选择支出分类")
            choices = categories
        case .side:
            title = String(localized: "选择账户")
            choices = money
        case .item:
            // A split can also go to an account: what a friend owes back.
            title = category == nil ? String(localized: "选择账户")
                : category == .income ? String(localized: "选择收入分类") : String(localized: "选择支出分类或账户")
            choices = draft.kind == .expense ? categories + money : category == nil ? money : categories
        }
        return NavigationStack {
            LedgerAccountPicker(
                closes: true, title: title,
                accounts: choices.filter(\.active).map {
                    LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                },
                selection: Binding(
                    get: {
                        switch target {
                        case let .side(divided): divided ? draft.dividedAccount : draft.wholeAccount
                        case let .item(index): draft.items.indices.contains(index) ? draft.items[index].account : ""
                        }
                    },
                    set: { account in
                        switch target {
                        case let .side(divided): draft.pick(account, dividedSide: divided)
                        case let .item(index): draft.setAccount(account, ofItem: index)
                        }
                    }))
        }
        .ledgerPrivacyProtectedSheet()
    }
}
