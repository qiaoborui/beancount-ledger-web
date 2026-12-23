import SwiftUI

/// The entry posting by posting: any number of accounts and currencies, cost
/// and price, and metadata.
struct ManualEntryPostingsView: View {
    let isNew: Bool
    let accounts: [LedgerAccount]
    let history: ManualEntryHistory
    let defaultCurrency: String
    @Binding var postings: [EditableTransactionPosting]
    @Binding var details: ManualEntryDetails
    @Binding var errorMessage: String?
    let saving: Bool
    /// nil when the keypad page cannot hold these postings.
    let onShowKeypad: (() -> Void)?
    let onCancel: () -> Void
    let onSave: () -> Void

    private struct Target: Identifiable { let id: UUID }

    @State private var accountTarget: Target?
    @State private var costTarget: Target?
    @State private var datePresented = false
    @State private var tagsPresented = false
    /// The field being typed in. Each has its own value: with one shared flag,
    /// moving from a field to the next can drop the keyboard.
    @FocusState private var focus: String?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, LedgerSpace.medium)
                    }
                    detailWell
                    heading(String(localized: "分录")) { balanceLabel }
                    VStack(spacing: 6) {
                        ForEach(Array(postings.enumerated()), id: \.element.id) { index, posting in
                            postingWell(index, posting)
                        }
                    }
                    addButton(String(localized: "添加分录")) {
                        postings.append(EditableTransactionPosting(account: "", amount: "", currency: defaultCurrency))
                    }
                    .accessibilityIdentifier("transaction-edit-add-posting")
                    heading(String(localized: "元数据")) { EmptyView() }
                    if !details.metadata.isEmpty { metadataWell }
                    addButton(String(localized: "添加字段")) { details.metadata.append(.init()) }
                        .accessibilityIdentifier("transaction-edit-add-metadata")
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.vertical, LedgerSpace.medium)
            }
            .scrollDismissesKeyboard(.interactively)
            if focus == nil { saveButton } else { doneButton }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page)
        .disabled(saving)
        .sheet(item: $accountTarget) { target in
            NavigationStack {
                LedgerAccountPicker(
                    closes: true, title: String(localized: "选择账户"),
                    accounts: accounts.filter(\.active).map {
                        LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                    },
                    selection: binding(target.id, \.account, default: ""))
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $costTarget) { target in
            if let index = postings.firstIndex(where: { $0.id == target.id }) {
                ManualEntryCostSheet(posting: postings[index], defaultCurrency: defaultCurrency) { changed in
                    if let index = postings.firstIndex(where: { $0.id == changed.id }) { postings[index] = changed }
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
        .sheet(isPresented: $datePresented) { ManualEntryDateSheet(date: $details.date) }
        .sheet(isPresented: $tagsPresented) { ManualEntryTagSheet(tags: $details.tags, known: history.tags) }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack {
            Button(action: onCancel) { ManualEntryRoundGlyph(symbol: "xmark") }
                .accessibilityLabel("取消")
                .accessibilityIdentifier("transaction-edit-cancel")
            Spacer()
            Text(isNew ? "分录" : "编辑分录").balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let onShowKeypad {
                Button {
                    focus = nil
                    onShowKeypad()
                } label: { ManualEntryRoundGlyph(symbol: "circle.grid.3x3") }
                    .accessibilityLabel("回到键盘记账")
                    .accessibilityIdentifier("manual-entry-keypad")
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, LedgerSpace.page)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    /// Takes the save button's place while typing. A keyboard toolbar would
    /// cover the page for VoiceOver.
    private var doneButton: some View {
        Button { focus = nil } label: { Text("完成").frame(maxWidth: .infinity) }
            .buttonStyle(.balanced(.outline))
            .accessibilityIdentifier("transaction-edit-keyboard-done")
            .padding(.horizontal, LedgerSpace.page)
            .padding(.vertical, LedgerSpace.small)
    }

    private var saveButton: some View {
        Button {
            LedgerFeedback.light()
            onSave()
        } label: {
            HStack(spacing: LedgerSpace.small) {
                if saving { ProgressView().tint(BalancedPalette.onFill) }
                Text(saving ? "正在验证…" : isNew ? "预览并保存" : "保存修改")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.balanced(.primary))
        .accessibilityLabel(saving ? "正在验证并保存" : isNew ? "预览并保存" : "保存修改")
        .accessibilityIdentifier("transaction-edit-save")
        .padding(.horizontal, LedgerSpace.page)
        .padding(.vertical, LedgerSpace.small)
    }

    // MARK: Details

    private var detailWell: some View {
        VStack(spacing: 0) {
            detailField(String(localized: "商户"), $details.payee, "transaction-edit-payee")
            rule
            detailField(String(localized: "说明"), $details.narration, "transaction-edit-narration")
            rule
            detailButton(String(localized: "日期"), LedgerDateLabel.monthDay(details.date), "transaction-edit-date") { datePresented = true }
            rule
            detailButton(String(localized: "标签"), details.tags.isEmpty ? String(localized: "无")
                         : details.tags.map { "#" + $0 }.joined(separator: " "), "transaction-edit-tags") { tagsPresented = true }
        }
        .modifier(ManualEntryWell())
    }

    private var rule: some View {
        Rectangle().fill(BalancedPalette.rule).frame(height: 0.5).padding(.horizontal, LedgerSpace.card)
    }

    private func detailField(_ title: String, _ text: Binding<String>, _ identifier: String) -> some View {
        HStack(spacing: LedgerSpace.medium) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).fixedSize()
            TextField("选填", text: text)
                .balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focus, equals: identifier)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, LedgerSpace.card)
        .frame(minHeight: 46)
    }

    private func detailButton(_ title: String, _ value: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            focus = nil
            action()
        } label: {
            HStack(spacing: LedgerSpace.medium) {
                Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).fixedSize()
                Spacer(minLength: 0)
                Text(value).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink).lineLimit(1)
            }
            .padding(.horizontal, LedgerSpace.card)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Postings

    private func heading(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 4)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var balanceLabel: some View {
        switch ManualEntryPostings.balance(postings) {
        case .balanced, .automatic:
            Text("已配平").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.income)
        case let .off(amounts):
            Text("还差 \(Self.text(amounts))").balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(BalancedPalette.expense)
        case .unknown:
            EmptyView()
        }
    }

    private static func text(_ amounts: [String: Decimal]) -> String {
        amounts.sorted { $0.key < $1.key }
            .map { "\(ManualEntryView.amountText($0.value).replacingOccurrences(of: "-", with: "−")) \($0.key)" }
            .joined(separator: "，")
    }

    private func postingWell(_ index: Int, _ posting: EditableTransactionPosting) -> some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            HStack(spacing: LedgerSpace.medium) {
                Button {
                    focus = nil
                    accountTarget = Target(id: posting.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(posting.account.isEmpty ? String(localized: "选择账户") : ManualEntryView.label(posting.account, in: accounts))
                            .balancedFont(size: LedgerType.body, weight: .medium)
                            .foregroundStyle(posting.account.isEmpty ? BalancedPalette.expense : BalancedPalette.ink)
                        if !posting.account.isEmpty {
                            Text(posting.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("transaction-edit-posting-account-\(index)")
                VStack(alignment: .trailing, spacing: 0) {
                    TextField(automaticAmount(index) ?? String(localized: "自动"), text: binding(posting.id, \.amount, default: ""))
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .monospacedDigit()
                        .keyboardType(.numbersAndPunctuation)
                        .focused($focus, equals: "amount-\(posting.id)")
                        .accessibilityLabel("第 \(index + 1) 条分录金额")
                        .accessibilityIdentifier("transaction-edit-posting-amount-\(index)")
                    TextField(defaultCurrency, text: binding(posting.id, \.currency, default: ""))
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                        .textInputAutocapitalization(.characters)
                        .focused($focus, equals: "currency-\(posting.id)")
                        .accessibilityLabel("第 \(index + 1) 条分录币种")
                        .accessibilityIdentifier("transaction-edit-posting-currency-\(index)")
                }
                .foregroundStyle(BalancedPalette.ink)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .frame(width: 112)
            }
            if showsFooter(posting) { HStack(spacing: 6) {
                if posting.amount.trimmingCharacters(in: .whitespaces).isEmpty {
                    capsule(String(localized: "自动配平"), filled: true)
                } else if takesCost(posting) {
                    Button { focus = nil; costTarget = Target(id: posting.id) } label: {
                        HStack(spacing: 6) {
                            if let cost = Self.costText(posting) { capsule(cost, filled: true) }
                            if let price = Self.priceText(posting) { capsule(price, filled: true) }
                            if !posting.hasCostOrPrice { capsule(String(localized: "＋ 成本或价格"), filled: false) }
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("transaction-edit-posting-cost-\(index)")
                }
                Spacer(minLength: 0)
                if postings.count > 2 {
                    Button {
                        LedgerFeedback.light()
                        focus = nil
                        withLedgerAnimation(LedgerMotion.entry) { postings.removeAll { $0.id == posting.id } }
                    } label: {
                        Image(systemName: "minus.circle").font(.system(size: 15)).foregroundStyle(BalancedPalette.meta)
                            .frame(width: 44, height: 32, alignment: .trailing).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除第 \(index + 1) 条分录")
                }
            } }
        }
        .padding(.horizontal, LedgerSpace.card)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .modifier(ManualEntryWell())
    }

    /// Anything but plain money of the ledger's own currency can have a cost
    /// or a price: a holding, a foreign currency.
    private func takesCost(_ posting: EditableTransactionPosting) -> Bool {
        posting.hasCostOrPrice || posting.currency.trimmingCharacters(in: .whitespaces).uppercased() != defaultCurrency
    }

    private func showsFooter(_ posting: EditableTransactionPosting) -> Bool {
        postings.count > 2 || takesCost(posting) || posting.amount.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func capsule(_ text: String, filled: Bool) -> some View {
        Text(text).balancedFont(size: LedgerType.note).monospacedDigit().lineLimit(1)
            .foregroundStyle(filled ? BalancedPalette.ink : BalancedPalette.meta)
            .padding(.horizontal, filled ? 10 : 0)
            .frame(minHeight: 24)
            .background { if filled { Capsule().fill(BalancedPalette.well) } }
    }

    private static func costText(_ posting: EditableTransactionPosting) -> String? {
        if let spec = posting.costSpec, !spec.isEmpty { return String(localized: "成本 \(spec)") }
        guard let amount = posting.costAmount else { return nil }
        return posting.costKind == "total" ? String(localized: "总成本 \(amount) \(posting.costCurrency ?? "")")
            : String(localized: "成本 \(amount) \(posting.costCurrency ?? "")")
    }

    private static func priceText(_ posting: EditableTransactionPosting) -> String? {
        guard let amount = posting.priceAmount else { return nil }
        return posting.priceKind == "total" ? String(localized: "总价 \(amount) \(posting.priceCurrency ?? "")")
            : String(localized: "价格 \(amount) \(posting.priceCurrency ?? "")")
    }

    /// What Beancount will fill into an empty amount, when one currency is left.
    private func automaticAmount(_ index: Int) -> String? {
        guard case let .automatic(position, amounts) = ManualEntryPostings.balance(postings), position == index,
              amounts.count == 1 else { return nil }
        return Self.text(amounts).components(separatedBy: " ").first
    }

    private func addButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.light()
            withLedgerAnimation(LedgerMotion.entry, action)
        } label: {
            Label(title, systemImage: "plus")
                .balancedFont(size: LedgerType.body)
                .foregroundStyle(BalancedPalette.secondary)
                .padding(.horizontal, 4)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Metadata

    private var metadataWell: some View {
        VStack(spacing: 0) {
            ForEach($details.metadata) { $field in
                HStack(spacing: LedgerSpace.small) {
                    TextField("字段名", text: $field.key)
                        .foregroundStyle(BalancedPalette.secondary)
                        .frame(maxWidth: 130)
                        .focused($focus, equals: "key-\(field.id)")
                        .accessibilityLabel("字段名")
                    TextField("内容", text: $field.text)
                        .foregroundStyle(BalancedPalette.ink)
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: "value-\(field.id)")
                        .accessibilityLabel("\(field.key) 的内容")
                    Button {
                        focus = nil
                        let id = field.id
                        withLedgerAnimation(LedgerMotion.entry) { details.metadata.removeAll { $0.id == id } }
                    } label: {
                        Image(systemName: "minus.circle").font(.system(size: 15)).foregroundStyle(BalancedPalette.meta)
                            .frame(width: 32, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除字段 \(field.key)")
                }
                .balancedMono(size: LedgerType.note)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.leading, LedgerSpace.card)
                .padding(.trailing, LedgerSpace.small)
                .frame(minHeight: 48)
            }
        }
        .modifier(ManualEntryWell())
        .accessibilityIdentifier("transaction-edit-metadata")
    }

    /// By identity: a posting removed while its field ends editing must not
    /// write into its neighbour.
    private func binding(_ id: UUID, _ path: WritableKeyPath<EditableTransactionPosting, String>, default fallback: String) -> Binding<String> {
        Binding(
            get: { postings.first { $0.id == id }?[keyPath: path] ?? fallback },
            set: { value in if let index = postings.firstIndex(where: { $0.id == id }) { postings[index][keyPath: path] = value } })
    }
}

private struct ManualEntryWell: ViewModifier {
    func body(content: Content) -> some View {
        content.background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}

/// The cost a holding was bought at, and the price it changed hands at.
private struct ManualEntryCostSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var posting: EditableTransactionPosting
    let defaultCurrency: String
    let onDone: (EditableTransactionPosting) -> Void

    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage { Section { StatusBanner(message: errorMessage) } }
                if posting.costSpec?.isEmpty == false {
                    Section {
                        TextField(String("{100.00 CNY, 2026-01-02}"), text: text(\.costSpec)).balancedMono(size: LedgerType.body)
                    } header: { Text("成本批次") } footer: { Text("按 Beancount 的写法填写；清空后可以改填金额。") }
                } else {
                    Section { fields(\.costKind, \.costAmount, \.costCurrency) } header: { Text("成本") }
                        footer: { Text("买入持仓时的价格，之后按它计算盈亏。") }
                }
                Section { fields(\.priceKind, \.priceAmount, \.priceCurrency) } header: { Text("价格") }
                    footer: { Text("成交或兑换时的价格，例如外币的汇率。") }
            }
            .autocorrectionDisabled()
            .navigationTitle("成本与价格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: done) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func fields(_ kind: WritableKeyPath<EditableTransactionPosting, String?>,
                        _ amount: WritableKeyPath<EditableTransactionPosting, String?>,
                        _ currency: WritableKeyPath<EditableTransactionPosting, String?>) -> some View {
        Picker("计价方式", selection: Binding(
            get: { posting[keyPath: amount] == nil ? "" : posting[keyPath: kind] ?? "unit" },
            set: { value in
                posting[keyPath: kind] = value.isEmpty ? nil : value
                posting[keyPath: amount] = value.isEmpty ? nil : posting[keyPath: amount] ?? ""
                posting[keyPath: currency] = value.isEmpty ? nil : posting[keyPath: currency] ?? defaultCurrency
            })) {
            Text("无").tag("")
            Text("单价").tag("unit")
            Text("总价").tag("total")
        }
        .pickerStyle(.segmented)
        if posting[keyPath: amount] != nil {
            HStack {
                TextField("金额", text: text(amount)).keyboardType(.decimalPad).monospacedDigit()
                TextField(defaultCurrency, text: text(currency)).textInputAutocapitalization(.characters)
                    .multilineTextAlignment(.trailing).frame(width: 90)
                    .accessibilityLabel("币种")
            }
        }
    }

    private func text(_ path: WritableKeyPath<EditableTransactionPosting, String?>) -> Binding<String> {
        Binding(get: { posting[keyPath: path] ?? "" }, set: { posting[keyPath: path] = $0 })
    }

    private func done() {
        if posting.costSpec?.trimmingCharacters(in: .whitespaces).isEmpty == true { posting.costSpec = nil }
        for (amount, currency) in [(\EditableTransactionPosting.costAmount, \EditableTransactionPosting.costCurrency),
                                   (\EditableTransactionPosting.priceAmount, \EditableTransactionPosting.priceCurrency)] {
            guard let value = posting[keyPath: amount] else { continue }
            let code = (posting[keyPath: currency] ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            guard ExactBookkeepingAmount.parse(value.trimmingCharacters(in: .whitespaces)) != nil,
                  code.range(of: "^[A-Z][A-Z0-9._-]*$", options: .regularExpression) != nil else {
                errorMessage = String(localized: "请填写有效的金额和币种")
                return
            }
            posting[keyPath: amount] = value.trimmingCharacters(in: .whitespaces)
            posting[keyPath: currency] = code
        }
        onDone(posting)
        dismiss()
    }
}
