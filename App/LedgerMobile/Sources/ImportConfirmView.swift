import SwiftUI

/// 逐笔确认: one imported entry at a time, with the same 从 → 到 well and
/// choices as 记一笔. The bill fixes the amount; the person says where it goes
/// or which account it came from.
struct ImportConfirmView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let entry: LedgerImportEntry
    let queue: ImportConfirmQueue
    /// Orders the choices; fixed while the review is open.
    let ranking: ManualEntryHistory
    /// An account the ledger lacks that the payment method most likely is.
    let suggestion: ImportFundingMapping.Suggestion?
    /// How many other entries miss the account of the same payment method.
    let sharedCount: Int
    let label: (String) -> String
    let onEdit: () -> Void
    let onExclude: () -> Void
    let onSkip: () -> Void
    /// Saves the review and closes it, for 问 Pilot; nil when it can't be kept.
    let onLeave: (() -> Void)?
    /// The confirmed entry, and whether its payment account also goes to the
    /// others paid the same way.
    let onConfirm: (LedgerImportEntry, Bool) -> Void

    @State private var draft: ImportConfirmDraft
    @State private var side: ImportConfirmDraft.Side
    @State private var pickerPresented = false
    @State private var sharesAccount = true
    @State private var asksPilot = false

    init(entry: LedgerImportEntry, queue: ImportConfirmQueue, ranking: ManualEntryHistory,
         suggestion: ImportFundingMapping.Suggestion?, sharedCount: Int, label: @escaping (String) -> String,
         onEdit: @escaping () -> Void, onExclude: @escaping () -> Void, onSkip: @escaping () -> Void, onLeave: (() -> Void)?,
         onConfirm: @escaping (LedgerImportEntry, Bool) -> Void) {
        self.entry = entry
        self.queue = queue
        self.ranking = ranking
        self.suggestion = suggestion
        self.sharedCount = sharedCount
        self.label = label
        self.onEdit = onEdit
        self.onExclude = onExclude
        self.onSkip = onSkip
        self.onLeave = onLeave
        self.onConfirm = onConfirm
        let draft = ImportConfirmDraft(entry: entry)
        _draft = State(initialValue: draft)
        _side = State(initialValue: draft.missingSide ?? draft.fundingSide.other)
    }

    private var accounts: [LedgerAccount] { session.ledger?.accounts ?? [] }
    private var asksForFunding: Bool { ImportReviewQueue.isMissingAccount(entry.fundingAccount) }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        style.foot = LedgerSpace.card
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "import-confirm", sections: [LedgerUIFormSection(id: "entry", items: items)])
        .ledgerListInPlace()
            .padding(.horizontal, horizontalSizeClass == .regular ? LedgerLayout.regularPagePadding : 0)
            .background(BalancedPalette.page)
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .sheet(isPresented: $pickerPresented) { accountPicker }
        .ledgerAskPilot(isPresented: $asksPilot, about: .importEntry(entry), onLeave: { onLeave?() })
    }

    private var items: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [
            .content(id: "head", head),
            .content(id: "kind", LedgerUIEntryKinds(kind: draft.kind, label: String(localized: "交易类型"), identifier: "import-confirm-kind",
                                                    foot: LedgerSpace.medium, select: LedgerUIFormAction { select($0) })),
            .content(id: "well", LedgerUIFlowWell(
                from: flowSide(.from), to: flowSide(.to), identifier: "import-confirm",
                swaps: draft.kind == .transfer && draft.missingSide == nil,
                choose: LedgerUIFormAction { goes in
                    LedgerFeedback.selection()
                    side = goes ? .to : .from
                },
                swap: LedgerUIFormAction { swap() })),
            choices,
        ]
        if asksForFunding, sharedCount > 0 {
            items.append(.content(id: "share", LedgerUIImportSwitch(
                id: "import-confirm-share", title: String(localized: "另外 \(sharedCount) 笔同样付款的也用这个账户"), on: sharesAccount,
                insets: NSDirectionalEdgeInsets(top: LedgerSpace.page, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page),
                set: LedgerUIFormAction { sharesAccount = $0 })))
        }
        if onLeave != nil, session.agentIsTab {
            let row = LedgerUICardEntry(id: "ask-pilot", symbol: "sparkles", title: String(localized: "问 Pilot 这笔账单"), chevron: true,
                                        tap: LedgerUIFormAction {
                                            LedgerFeedback.light()
                                            asksPilot = true
                                        })
            items.append(.content(id: "pilot", LedgerUICardRows(
                items: [.entry(row)],
                insets: NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page),
                large: dynamicTypeSize.isAccessibilitySize)))
        }
        return items
    }

    // MARK: Head

    /// Who, how much and when. A tap opens the entry's other fields.
    private var head: LedgerUIImportEntryHead {
        LedgerUIImportEntryHead(
            progress: Double(queue.index + 1) / Double(max(1, queue.ids.count)),
            payee: entry.payee.isEmpty ? String(localized: "未命名交易") : entry.payee, amount: amountText,
            income: draft.kind == .income && draft.moneyIn, detail: detail, tap: LedgerUIFormAction { onEdit() })
    }

    private var amountText: String {
        let amount = MoneyText.format(minorUnits: Int((entry.amount * 100).rounded()), currency: entry.currency,
                                      showsCurrency: entry.currency != (session.ledger?.valuationCurrency ?? "CNY"))
        if draft.kind == .transfer { return amount }
        return (draft.moneyIn ? "+" : "−") + amount
    }

    private var detail: String {
        let day = ImportDateText.day(entry.date)
        let method = entry.paymentMethod
        if asksForFunding, !method.isEmpty { return String(localized: "\(day)，付款方式「\(method)」") }
        let note = entry.narration.isEmpty ? method : entry.narration
        return note.isEmpty ? day : String(localized: "\(day)，\(note)")
    }

    // MARK: From and to

    private func flowSide(_ value: ImportConfirmDraft.Side) -> LedgerUIFlowWell.Side {
        let account = draft.account(value)
        return .init(name: account.isEmpty ? nil : name(account), caption: caption(value), selected: side == value)
    }

    /// The suggested account is not in the ledger yet, so it has no name there.
    private func name(_ account: String) -> String {
        if let suggestion, suggestion.account == account { return suggestion.alias }
        return label(account)
    }

    private func caption(_ value: ImportConfirmDraft.Side) -> String {
        if draft.categories(value) != nil { return String(localized: "分类") }
        let account = draft.account(value)
        if !account.isEmpty, !accounts.contains(where: { $0.account == account && $0.active }) {
            return String(localized: "写入时新建")
        }
        if !account.isEmpty, value == draft.fundingSide, account == entry.fundingAccount { return String(localized: "账单写明") }
        if draft.kind == .transfer { return value == .from ? String(localized: "转出账户") : String(localized: "转入账户") }
        return value == .from ? String(localized: "付款账户") : String(localized: "收款账户")
    }

    private func select(_ kind: ManualEntryKind) {
        LedgerFeedback.selection()
        draft.select(kind)
        side = draft.missingSide ?? draft.fundingSide.other
    }

    private func swap() {
        LedgerFeedback.selection()
        draft.swap()
    }

    /// Sets the raised side and moves on to the other one while it is empty.
    private func pick(_ account: String) {
        draft.pick(account, side)
        if let missing = draft.missingSide { side = missing }
    }

    // MARK: Choices

    private var choices: LedgerUIFormItem {
        let selected = draft.account(side)
        if let kind = draft.categories(side) {
            let mark = "import-confirm-category-"
            let rounds = shown(categories(kind), selected: selected, limit: 9).map { account in
                LedgerUIRoundChoices.Choice(id: mark + account.account, title: account.displayLabel,
                                            symbol: LedgerCategoryList.icon(for: account, kind: kind), selected: account.account == selected)
            }
            let all = LedgerUIRoundChoices.Choice(id: "import-confirm-all-categories", title: String(localized: "全部"), symbol: "ellipsis",
                                                  spoken: String(localized: "全部分类"))
            return .content(id: "categories", LedgerUIRoundChoices(choices: rounds + [all], pick: LedgerUIFormAction { id in
                if id.hasPrefix(mark) { pick(String(id.dropFirst(mark.count))) } else { pickerPresented = true }
            }))
        }
        let mark = "import-confirm-account-"
        var tiles: [LedgerUIAccountChoices.Choice] = []
        if let suggestion, side == draft.fundingSide {
            tiles.append(.init(id: "import-confirm-new-account", title: suggestion.alias, caption: String(localized: "写入时新建"),
                               symbol: "plus", selected: suggestion.account == selected))
        }
        tiles += shown(moneyAccounts, selected: selected, limit: tiles.isEmpty ? 5 : 4).map { account in
            LedgerUIAccountChoices.Choice(id: mark + account.account, title: account.displayLabel, caption: balanceText(account.account),
                                          symbol: ManualEntryView.symbol(account.account), selected: account.account == selected)
        }
        tiles.append(.init(id: "import-confirm-all-accounts", title: String(localized: "全部账户"),
                           caption: String(localized: "\(moneyAccounts.count) 个"), symbol: "ellipsis"))
        return .content(id: "accounts", LedgerUIAccountChoices(choices: tiles, pick: LedgerUIFormAction { id in
            if id.hasPrefix(mark) {
                pick(String(id.dropFirst(mark.count)))
            } else if id == "import-confirm-new-account", let suggestion {
                pick(suggestion.account)
            } else {
                pickerPresented = true
            }
        }))
    }

    private var moneyAccounts: [LedgerAccount] { accounts.filter { $0.active && ManualEntryView.holdsMoney($0) } }

    private func categories(_ kind: CategoryKind) -> [LedgerAccount] {
        accounts.filter {
            $0.active && $0.account.hasPrefix(kind.rawValue + ":") && !ImportReviewQueue.isMissingAccount($0.account)
        }
    }

    private func shown(_ all: [LedgerAccount], selected: String, limit: Int) -> [LedgerAccount] {
        ranking.shown(all, selected: accounts.first { $0.account == selected }, limit: limit)
    }

    private func balanceText(_ account: String) -> String? {
        guard session.amountsVisible, let row = session.ledger?.accountBalances.first(where: {
            $0.account == account && $0.currency == entry.currency
        }) else { return nil }
        let amount = MoneyText.format(minorUnits: abs(row.amount), currency: entry.currency)
        if account.hasPrefix("Liabilities:"), row.amount < 0 { return String(localized: "欠 \(amount)") }
        return (row.amount < 0 ? "−" : "") + amount
    }

    private var accountPicker: some View {
        let category = draft.categories(side)
        let choices = category.map(categories) ?? moneyAccounts
        return NavigationStack {
            LedgerAccountPicker(
                closes: true,
                title: category == nil ? String(localized: "选择账户")
                    : category == .income ? String(localized: "选择收入分类") : String(localized: "选择支出分类"),
                accounts: choices.map {
                    LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                },
                selection: Binding(get: { draft.account(side) }, set: { pick($0) }))
        }
        .ledgerPrivacyProtectedSheet()
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: LedgerSpace.small) {
            Button("不导入", action: onExclude)
                .buttonStyle(.balanced(.outline))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("import-confirm-exclude")
            Button("跳过", action: onSkip)
                .buttonStyle(.balanced(.outline))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("import-confirm-skip")
            Button(queue.isLast ? String(localized: "完成") : String(localized: "下一笔")) {
                guard let result = draft.result else { return }
                onConfirm(result, asksForFunding && sharedCount > 0 && sharesAccount)
            }
            .buttonStyle(.balanced(.primary, disabled: draft.result == nil))
            .disabled(draft.result == nil)
            .accessibilityIdentifier("import-confirm-next")
        }
        .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
        .ledgerGlassDock()
    }
}
