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

    private enum Field: Hashable { case payee, narration }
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
    @State private var height: CGFloat = 0
    @FocusState private var field: Field?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }
                            .padding(.horizontal, LedgerSpace.page)
                            .padding(.top, LedgerSpace.small)
                    }
                    amountRow
                    if draft.isSplit { splitWell } else { flowWell }
                    if editingText {
                        textFields
                        suggestions
                    } else if !draft.isSplit {
                        choices
                    }
                }
                .padding(.bottom, LedgerSpace.card)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            if editingText {
                Button(action: endText) { Text("完成").frame(maxWidth: .infinity) }
                    .buttonStyle(.balanced(.primary))
                    .accessibilityIdentifier("manual-entry-note-done")
                    .padding(.horizontal, LedgerSpace.page)
                    .padding(.vertical, LedgerSpace.small)
            } else {
                chips
                ManualEntryKeypadView(
                    actionTitle: actionTitle, saving: saving, keyHeight: height > 0 && height < 700 ? 44 : 52,
                    edit: editAmount, onAction: act)
                    .padding(.horizontal, LedgerSpace.page)
                    .padding(.bottom, LedgerSpace.small)
            }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !editingText { height = $0 } }
        .disabled(saving)
        .sheet(item: $picker) { accountPicker($0) }
        .sheet(isPresented: $datePresented) { ManualEntryDateSheet(date: $details.date) }
        .sheet(isPresented: $tagsPresented) { ManualEntryTagSheet(tags: $details.tags, known: history.tags) }
        // A complaint about the entry is out of date once it changes.
        .onChange(of: draft) { errorMessage = nil }
        .onChange(of: details) { errorMessage = nil }
        .onChange(of: field) { old, new in
            // Moving from one field to the other passes straight through.
            if old != nil, new == nil { endText() }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: LedgerSpace.small) {
            Button(action: onCancel) { ManualEntryRoundGlyph(symbol: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("取消")
                .accessibilityIdentifier("transaction-edit-cancel")
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(ManualEntryKind.allCases) { kind in
                    let selected = draft.kind == kind
                    Button { select(kind) } label: {
                        Text(kind.title)
                            .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                            .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background { if selected { Capsule().fill(BalancedPalette.mark) } }
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("manual-entry-kind-\(kind.rawValue)")
                }
            }
            .padding(.horizontal, 4)
            .background(BalancedPalette.sunken, in: Capsule())
            .layoutPriority(1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(isNew ? "记一笔" : "编辑交易")
            Spacer(minLength: 0)
            Menu {
                Button("分录与元数据", systemImage: "list.bullet.rectangle") { endText(); onShowPostings() }
                    .accessibilityIdentifier("manual-entry-postings")
                if draft.isSplit {
                    Button("合并为一项", systemImage: "arrow.triangle.merge", action: merge)
                } else {
                    Button("拆成几项", systemImage: "arrow.triangle.branch", action: split)
                }
            } label: {
                ManualEntryRoundGlyph(symbol: "ellipsis")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
            .accessibilityIdentifier("manual-entry-more")
        }
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    // MARK: Amount

    private var editsTotal: Bool { activeItem == nil }

    private var amountRow: some View {
        HStack(alignment: .lastTextBaseline, spacing: LedgerSpace.small) {
            Button {
                endText()
                activeItem = nil
            } label: {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(ManualEntryDefaults.currencySymbol(draft.currency))
                        .balancedFont(size: LedgerType.title, weight: .medium, relativeTo: .title)
                        .foregroundStyle(BalancedPalette.meta)
                    Text(draft.total.displayText.replacingOccurrences(of: "-", with: "−"))
                        .balancedFont(size: LedgerType.entry, weight: .semibold, relativeTo: .largeTitle)
                        .monospacedDigit()
                        .tracking(-1)
                        .foregroundStyle(draft.total.value == 0 ? BalancedPalette.edge
                                         : draft.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .contentTransition(.numericText())
                    if !editingText, editsTotal {
                        Capsule().fill(BalancedPalette.ink).frame(width: 2, height: 34)
                            .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("金额 \(draft.total.displayText) \(draft.currency)")
            .accessibilityIdentifier("manual-entry-amount")
            Spacer(minLength: LedgerSpace.small)
            VStack(alignment: .trailing, spacing: 0) {
                currencyMenu
                if draft.total.isCalculationPending {
                    Text(verbatim: "= \(ExactBookkeepingAmount.text(draft.total.value).replacingOccurrences(of: "-", with: "−"))")
                        .balancedFont(size: LedgerType.title)
                        .monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
            }
            .fixedSize()
        }
        .ledgerAnimation(LedgerMotion.entry, value: draft.total)
        .padding(.horizontal, LedgerSpace.page + 4)
        .padding(.top, LedgerSpace.medium)
        .padding(.bottom, LedgerSpace.medium)
    }

    private var currencies: [String] {
        var list = ["CNY", "USD", "EUR", "HKD", "JPY", "GBP"]
        for code in commodities + [draft.currency] where !code.isEmpty && !list.contains(code) { list.append(code) }
        return list
    }

    private var currencyMenu: some View {
        Menu {
            Picker("币种", selection: $draft.currency) {
                ForEach(currencies, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(draft.currency).balancedFont(size: LedgerType.note)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(BalancedPalette.meta)
            .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("选择货币，当前\(draft.currency)")
    }

    // MARK: From and to

    /// Income comes from its category; the other kinds go to theirs.
    private var dividedIsFrom: Bool { draft.kind == .income }

    private var flowWell: some View {
        HStack(spacing: 5) {
            side(String(localized: "从"), divided: dividedIsFrom)
            side(String(localized: "到"), divided: !dividedIsFrom)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(5)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .overlay {
            if draft.kind == .transfer {
                Button(action: swapSides) { arrow("arrow.left.arrow.right").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("对调转出和转入账户")
            } else {
                arrow("arrow.right").allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, LedgerSpace.page)
        .ledgerAnimation(LedgerMotion.toggle, value: choosesDivided)
    }

    private func arrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(BalancedPalette.onMark)
            .frame(width: 26, height: 26)
            .background(BalancedPalette.mark, in: Circle())
            .padding(3)
            .background(BalancedPalette.sunken, in: Circle())
    }

    private func side(_ title: String, divided: Bool) -> some View {
        let account = divided ? draft.dividedAccount : draft.wholeAccount
        let selected = !editingText && choosesDivided == divided
        let caption = caption(for: account, receiving: divided != dividedIsFrom)
        let trailing = divided != dividedIsFrom
        return Button {
            LedgerFeedback.selection()
            endText()
            choosesDivided = divided
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                Text(account.isEmpty ? String(localized: "请选择") : Self.label(account, in: accounts))
                    .balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(account.isEmpty ? BalancedPalette.expense : BalancedPalette.ink)
                    .contentTransition(.opacity)
                Text(caption ?? " ").balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.leading, trailing ? 20 : 12)
            .padding(.trailing, trailing ? 10 : 18)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: LedgerRound.card - 5, style: .continuous).fill(BalancedPalette.raised)
                        .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, account.isEmpty ? String(localized: "请选择") : Self.label(account, in: accounts), caption]
            .compactMap(\.self).joined(separator: "，"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(trailing ? "manual-entry-to" : "manual-entry-from")
    }

    // MARK: Choices

    @ViewBuilder
    private var choices: some View {
        if choosesDivided, let category = draft.kind.category {
            categoryGrid(category)
        } else {
            accountGrid
        }
    }

    private func categoryGrid(_ kind: CategoryKind) -> some View {
        let shown = shown(category: kind, limit: 9)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 14) {
            ForEach(shown, id: \.account) { account in
                categoryButton(account.label, symbol: LedgerCategoryList.icon(for: account, kind: kind),
                               selected: account.account == draft.dividedAccount) {
                    draft.dividedAccount = account.account
                }
                .accessibilityIdentifier("manual-entry-category-\(account.account)")
            }
            categoryButton(String(localized: "全部"), symbol: "ellipsis", selected: false) { picker = .side(divided: true) }
                .accessibilityLabel("全部分类")
                .accessibilityIdentifier("manual-entry-all-categories")
        }
        .padding(.horizontal, 14)
        .padding(.top, LedgerSpace.page)
    }

    private func categoryButton(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: outlineGlyph(symbol))
                    .font(.system(size: 19))
                    .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.ink)
                    .frame(width: 50, height: 50)
                    .background(selected ? BalancedPalette.mark : BalancedPalette.sunken, in: Circle())
                Text(title)
                    .balancedFont(size: LedgerType.note, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accountGrid: some View {
        let selected = choosesDivided ? draft.dividedAccount : draft.wholeAccount
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
            ForEach(shown(selected: selected, limit: 5), id: \.account) { account in
                accountButton(account.label, caption: balanceText(account.account), symbol: Self.symbol(account.account),
                              selected: account.account == selected) {
                    draft.pick(account.account, dividedSide: choosesDivided)
                }
                .accessibilityIdentifier("manual-entry-account-\(account.account)")
            }
            accountButton(String(localized: "全部账户"), caption: String(localized: "\(moneyAccounts.count) 个"), symbol: "ellipsis",
                          selected: false) { picker = .side(divided: choosesDivided) }
                .accessibilityIdentifier("manual-entry-all-accounts")
        }
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, LedgerSpace.card)
    }

    private func accountButton(_ title: String, caption: String?, symbol: String, selected: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 16)).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).balancedFont(size: LedgerType.body, weight: .medium)
                    if let caption {
                        Text(caption).balancedFont(size: LedgerType.note).monospacedDigit()
                            .foregroundStyle(selected ? BalancedPalette.onMark.opacity(0.75) : BalancedPalette.meta)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(selected ? BalancedPalette.mark : BalancedPalette.sunken,
                        in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Split

    private var splitWell: some View {
        VStack(alignment: .leading, spacing: 0) {
            if dividedIsFrom {
                itemRows(String(localized: "从"))
                wholeRow(String(localized: "到"))
            } else {
                wholeRow(String(localized: "从"))
                itemRows(String(localized: "到"))
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .padding(.horizontal, LedgerSpace.page)
        .ledgerAnimation(LedgerMotion.entry, value: draft)
        .ledgerAnimation(LedgerMotion.toggle, value: activeItem)
    }

    private func splitCaption(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
    }

    private func wholeRow(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            splitCaption(title)
            Button { picker = .side(divided: false) } label: {
                splitLabel(draft.wholeAccount, caption: balanceText(draft.wholeAccount), amount: draft.total.value, automatic: false)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func itemRows(_ title: String) -> some View {
        splitCaption(title)
        ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
            let last = index == draft.items.count - 1
            HStack(spacing: 0) {
                Button { picker = .item(index) } label: {
                    splitName(item.account, caption: last ? String(localized: "自动补足余下的金额") : nil)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manual-entry-item-\(index)")
                Button { if !last { activeItem = index } } label: {
                    splitAmount(draft.amount(ofItem: index), typed: last ? nil : item.keypad.displayText, automatic: last)
                }
                .buttonStyle(.plain)
                .disabled(last)
                .accessibilityIdentifier("manual-entry-item-amount-\(index)")
                Button {
                    LedgerFeedback.light()
                    activeItem = nil
                    draft.removeItem(index)
                } label: {
                    Image(systemName: "minus.circle").font(.system(size: 15)).foregroundStyle(BalancedPalette.meta)
                        .frame(width: 36, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除第 \(index + 1) 项")
            }
            .background {
                if activeItem == index {
                    RoundedRectangle(cornerRadius: LedgerRound.card - 5, style: .continuous).fill(BalancedPalette.raised)
                        .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                }
            }
        }
        Button {
            LedgerFeedback.light()
            let index = draft.addItem()
            activeItem = index
            picker = .item(index)
        } label: {
            Label("再加一项", systemImage: "plus")
                .balancedFont(size: LedgerType.body)
                .foregroundStyle(BalancedPalette.secondary)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func splitLabel(_ account: String, caption: String?, amount: Decimal, automatic: Bool) -> some View {
        HStack(spacing: 0) {
            splitName(account, caption: caption)
            splitAmount(amount, typed: nil, automatic: automatic).padding(.trailing, 36)
        }
    }

    private func splitName(_ account: String, caption: String?) -> some View {
        HStack(spacing: LedgerSpace.medium) {
            Image(systemName: account.isEmpty ? "plus" : symbol(account))
                .font(.system(size: 15))
                .foregroundStyle(BalancedPalette.ink)
                .frame(width: 34, height: 34)
                .background(BalancedPalette.well, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(account.isEmpty ? String(localized: "选择去处") : Self.label(account, in: accounts))
                    .balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                if let caption {
                    Text(caption).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private func splitAmount(_ amount: Decimal, typed: String?, automatic: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if automatic {
                Text("余下").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            Text((typed ?? Self.amountText(amount)).replacingOccurrences(of: "-", with: "−"))
                .balancedFont(size: LedgerType.body, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(amount < 0 ? BalancedPalette.expense : BalancedPalette.ink)
                .contentTransition(.numericText())
        }
        .lineLimit(1)
        .frame(minWidth: 60, minHeight: 44, alignment: .trailing)
        .contentShape(Rectangle())
    }

    // MARK: Payee, note, date, tags

    private var chips: some View {
        HStack(spacing: LedgerSpace.small) {
            Button(action: beginText) {
                chip("pencil", noteText ?? (draft.kind == .transfer ? String(localized: "备注") : String(localized: "商户、备注")), quiet: noteText == nil, fills: true)
            }
            .accessibilityLabel(noteText.map { String(localized: "商户和备注，\($0)") } ?? String(localized: "填写商户和备注"))
            .accessibilityIdentifier("manual-entry-note")
            Button { datePresented = true } label: { chip("calendar", dateText) }
                .accessibilityLabel("选择日期，当前\(dateText)")
                .accessibilityIdentifier("manual-entry-date")
            Button { tagsPresented = true } label: { chip("tag", details.tags.isEmpty ? nil : "\(details.tags.count)") }
                .accessibilityLabel(details.tags.isEmpty ? String(localized: "添加标签")
                                    : String(localized: "标签：\(details.tags.joined(separator: "、"))"))
                .accessibilityIdentifier("manual-entry-tags")
            if !draft.isSplit {
                Button(action: split) { chip("arrow.triangle.branch", nil) }
                    .accessibilityLabel("拆成几项")
                    .accessibilityIdentifier("manual-entry-split")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, LedgerSpace.small)
        .padding(.bottom, LedgerSpace.medium)
    }

    private func chip(_ symbol: String, _ text: String?, quiet: Bool = false, fills: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13))
            if let text { Text(text).balancedFont(size: LedgerType.body).monospacedDigit().lineLimit(1) }
            if fills { Spacer(minLength: 0) }
        }
        .foregroundStyle(quiet ? BalancedPalette.meta : BalancedPalette.ink)
        .padding(.horizontal, 14)
        .frame(minWidth: 44, minHeight: 44)
        .background(BalancedPalette.sunken, in: Capsule())
        .contentShape(Capsule())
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

    private var textFields: some View {
        VStack(spacing: 6) {
            textField(draft.kind == .income ? String(localized: "付款方") : String(localized: "商户"), $details.payee, .payee)
                .onAppear { field = draft.kind == .transfer ? .narration : .payee }
            textField(String(localized: "备注"), $details.narration, .narration)
        }
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, LedgerSpace.medium)
    }

    private func textField(_ title: String, _ text: Binding<String>, _ value: Field) -> some View {
        HStack(spacing: LedgerSpace.card) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            TextField("选填", text: text)
                .balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($field, equals: value)
                .submitLabel(value == .payee ? .next : .done)
                .onSubmit { if value == .payee { field = .narration } else { endText() } }
                .accessibilityLabel(title)
                .accessibilityIdentifier(value == .payee ? "manual-entry-payee" : "manual-entry-narration")
        }
        .padding(.horizontal, LedgerSpace.card)
        .frame(minHeight: 52)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { field = value }
    }

    @ViewBuilder
    private var suggestions: some View {
        if field == .payee, draft.kind != .transfer {
            let found = history.merchants(matching: details.payee, kind: draft.kind, limit: 4)
                .filter { $0.payee != details.payee }
            VStack(spacing: 0) {
                ForEach(found) { merchant in
                    Button { use(merchant) } label: { suggestionRow(merchant) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("manual-entry-merchant-\(merchant.payee)")
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, LedgerSpace.small)
        }
    }

    private func suggestionRow(_ merchant: ManualEntryHistory.Merchant) -> some View {
        HStack(spacing: LedgerSpace.medium) {
            Image(systemName: symbol(merchant.category))
                .font(.system(size: 15))
                .frame(width: 34, height: 34)
                .background(BalancedPalette.well, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(merchant.payee).balancedFont(size: LedgerType.body, weight: .medium)
                if !draft.isSplit {
                    Text("带入：\(Self.label(merchant.category, in: accounts)) · \(Self.label(merchant.funding, in: accounts))")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
            }
            Spacer(minLength: LedgerSpace.small)
            Text("用过 \(merchant.count) 次").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize()
        }
        .foregroundStyle(BalancedPalette.ink)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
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
        withLedgerAnimation(LedgerMotion.toggle) {
            draft.select(kind)
            choosesDivided = true
        }
    }

    private func swapSides() {
        LedgerFeedback.selection()
        withLedgerAnimation(LedgerMotion.toggle) { (draft.source, draft.target) = (draft.target, draft.source) }
    }

    private func split() {
        LedgerFeedback.selection()
        endText()
        draft.total.evaluateToResult()
        withLedgerAnimation(LedgerMotion.disclose) {
            draft.split()
            // Without a total yet, that comes first.
            activeItem = draft.total.value > 0 ? 0 : nil
        }
    }

    private func merge() {
        LedgerFeedback.selection()
        activeItem = nil
        withLedgerAnimation(LedgerMotion.disclose) { draft.merge() }
    }

    private func beginText() {
        errorMessage = nil
        withLedgerAnimation(LedgerMotion.disclose) { editingText = true }
    }

    private func endText() {
        guard editingText else { return }
        field = nil
        withLedgerAnimation(LedgerMotion.disclose) { editingText = false }
    }

    private func use(_ merchant: ManualEntryHistory.Merchant) {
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

    /// The most used accounts, with a choice made elsewhere (全部, a merchant)
    /// in the last place.
    private func shown(_ all: [LedgerAccount], selected: String, limit: Int) -> [LedgerAccount] {
        var shown = Array(ranking.ranked(all).prefix(limit))
        if !selected.isEmpty, !shown.contains(where: { $0.account == selected }),
           let account = accounts.first(where: { $0.account == selected }) {
            if shown.count == limit { shown.removeLast() }
            shown.append(account)
        }
        return shown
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
