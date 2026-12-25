import SwiftUI

/// 逐笔确认: one imported entry at a time, with the same 从 → 到 well and
/// choices as 记一笔. The bill fixes the amount; the person says where it goes
/// or which account it came from.
struct ImportConfirmView: View {
    @EnvironmentObject private var session: LedgerSession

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

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                progress
                head
                LedgerEntryKindBar(selection: draft.kind, label: String(localized: "交易类型"),
                                   identifier: "import-confirm-kind", onSelect: { select($0) })
                    .padding(.bottom, LedgerSpace.medium)
                LedgerFlowWell(from: flowSide(.from), to: flowSide(.to), identifier: "import-confirm",
                               onSelectFrom: { side = .from }, onSelectTo: { side = .to },
                               swaps: draft.kind == .transfer && draft.missingSide == nil, onSwap: { swap() })
                choices
                if asksForFunding, sharedCount > 0 { shareToggle }
                if onLeave != nil, session.agentIsTab {
                    LedgerAskPilotRow(title: String(localized: "问 Pilot 这笔账单")) { asksPilot = true }
                        .padding(.horizontal, LedgerSpace.page)
                        .padding(.top, LedgerSpace.section)
                }
            }
            .padding(.bottom, LedgerSpace.card)
            .ledgerAdaptivePageWidth()
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("import-confirm")
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .sheet(isPresented: $pickerPresented) { accountPicker }
        .ledgerAskPilot(isPresented: $asksPilot, about: .importEntry(entry), onLeave: { onLeave?() })
    }

    // MARK: Head

    private var progress: some View {
        GeometryReader { proxy in
            Capsule().fill(BalancedPalette.well)
                .overlay(alignment: .leading) {
                    Capsule().fill(BalancedPalette.ink)
                        .frame(width: proxy.size.width * CGFloat(queue.index + 1) / CGFloat(queue.ids.count))
                }
        }
        .frame(height: 4)
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, LedgerSpace.small)
        .accessibilityHidden(true)
    }

    /// Who, how much and when. A tap opens the entry's other fields.
    private var head: some View {
        Button(action: onEdit) {
            VStack(spacing: LedgerSpace.tight) {
                Text(entry.payee.isEmpty ? String(localized: "未命名交易") : entry.payee)
                    .balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title2)
                    .foregroundStyle(BalancedPalette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(amountText)
                    .balancedFont(size: LedgerType.hero, weight: .medium, relativeTo: .largeTitle)
                    .monospacedDigit()
                    .foregroundStyle(draft.kind == .income && draft.moneyIn ? BalancedPalette.income : BalancedPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                HStack(spacing: 5) {
                    Text(detail).lineLimit(2).multilineTextAlignment(.center)
                    Image(systemName: "pencil").accessibilityHidden(true)
                }
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.meta)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, LedgerSpace.page)
            .padding(.vertical, LedgerSpace.section)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("编辑日期、标题和标签")
        .accessibilityIdentifier("import-confirm-edit")
    }

    private var amountText: String {
        let amount = MoneyText.format(minorUnits: Int((entry.amount * 100).rounded()), currency: entry.currency,
                                      showsCurrency: entry.currency != (session.ledger?.valuationCurrency ?? "CNY"))
        if draft.kind == .transfer { return amount }
        return (draft.moneyIn ? "+" : "−") + amount
    }

    private var detail: String {
        let day = ImportDateText.day(entry.date)
        let method = (entry.method ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if asksForFunding, !method.isEmpty { return String(localized: "\(day)，付款方式「\(method)」") }
        let note = entry.narration.isEmpty ? method : entry.narration
        return note.isEmpty ? day : String(localized: "\(day)，\(note)")
    }

    // MARK: From and to

    private func flowSide(_ value: ImportConfirmDraft.Side) -> LedgerFlowWell.Side {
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
        withLedgerAnimation(LedgerMotion.toggle) {
            draft.select(kind)
            side = draft.missingSide ?? draft.fundingSide.other
        }
    }

    private func swap() {
        LedgerFeedback.selection()
        withLedgerAnimation(LedgerMotion.toggle) { draft.swap() }
    }

    /// Sets the raised side and moves on to the other one while it is empty.
    private func pick(_ account: String) {
        withLedgerAnimation(LedgerMotion.toggle) {
            draft.pick(account, side)
            if let missing = draft.missingSide { side = missing }
        }
    }

    // MARK: Choices

    @ViewBuilder
    private var choices: some View {
        let selected = draft.account(side)
        if let kind = draft.categories(side) {
            LedgerCategoryChoiceGrid {
                ForEach(shown(categories(kind), selected: selected, limit: 9), id: \.account) { account in
                    LedgerCategoryChoice(title: account.displayLabel, symbol: LedgerCategoryList.icon(for: account, kind: kind),
                                         selected: account.account == selected) { pick(account.account) }
                        .accessibilityIdentifier("import-confirm-category-\(account.account)")
                }
                LedgerCategoryChoice(title: String(localized: "全部"), symbol: "ellipsis", selected: false) { pickerPresented = true }
                    .accessibilityLabel("全部分类")
                    .accessibilityIdentifier("import-confirm-all-categories")
            }
        } else {
            let offersNew = suggestion != nil && side == draft.fundingSide
            LedgerAccountChoiceGrid {
                if offersNew, let suggestion {
                    LedgerAccountChoiceTile(title: suggestion.alias, caption: String(localized: "写入时新建"), symbol: "plus",
                                            selected: suggestion.account == selected) { pick(suggestion.account) }
                        .accessibilityIdentifier("import-confirm-new-account")
                }
                ForEach(shown(moneyAccounts, selected: selected, limit: offersNew ? 4 : 5), id: \.account) { account in
                    LedgerAccountChoiceTile(title: account.displayLabel, caption: balanceText(account.account),
                                            symbol: ManualEntryView.symbol(account.account),
                                            selected: account.account == selected) { pick(account.account) }
                        .accessibilityIdentifier("import-confirm-account-\(account.account)")
                }
                LedgerAccountChoiceTile(title: String(localized: "全部账户"), caption: String(localized: "\(moneyAccounts.count) 个"),
                                        symbol: "ellipsis", selected: false) { pickerPresented = true }
                    .accessibilityIdentifier("import-confirm-all-accounts")
            }
        }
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

    private var shareToggle: some View {
        Toggle("另外 \(sharedCount) 笔同样付款的也用这个账户", isOn: $sharesAccount)
            .balancedFont(size: LedgerType.body)
            .toggleStyle(BalancedToggleStyle())
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, LedgerSpace.page)
            .accessibilityIdentifier("import-confirm-share")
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
