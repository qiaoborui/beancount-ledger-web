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
    @State private var writing = false

    var body: some View {
        LedgerUIEntryPage(bar: LedgerUIEntryPart("bar", bar), parts: parts, foot: [foot], enabled: !saving, end: LedgerSpace.medium, errorMessage: $errorMessage,
                          writing: { writing = $0 })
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

    // MARK: The page

    private var bar: LedgerUIEntryTitleBar {
        LedgerUIEntryTitleBar(
            title: isNew ? String(localized: "分录") : String(localized: "编辑分录"),
            close: LedgerUIFormAction { onCancel() },
            keypad: onShowKeypad.map { show in
                LedgerUIFormAction {
                    LedgerUI.endEditing()
                    show()
                }
            })
    }

    /// 完成 takes the save button's place while typing. A keyboard toolbar
    /// would cover the page for VoiceOver.
    private var foot: LedgerUIEntryPart {
        if writing {
            return LedgerUIEntryPart("done", LedgerUIEntryButton(id: "transaction-edit-keyboard-done", title: String(localized: "完成"), look: .outline,
                                                                 tap: LedgerUIFormAction { LedgerUI.endEditing() }))
        }
        let title = isNew ? String(localized: "预览并保存") : String(localized: "保存修改")
        return LedgerUIEntryPart("save", LedgerUIEntryButton(
            id: "transaction-edit-save", title: saving ? String(localized: "正在验证…") : title,
            spoken: saving ? String(localized: "正在验证并保存") : title, busy: saving,
            tap: LedgerUIFormAction {
                LedgerFeedback.light()
                onSave()
            }))
    }

    private var parts: [LedgerUIEntryPart] {
        let balance = balanceText
        var parts = [
            LedgerUIEntryPart("details", detailWell),
            LedgerUIEntryPart("heading-postings", LedgerUIEntryHeading(title: String(localized: "分录"), aside: balance?.0, token: balance?.1 ?? .meta)),
        ]
        for (index, posting) in postings.enumerated() { parts.append(LedgerUIEntryPart(posting.id.uuidString, well(index, posting))) }
        parts.append(LedgerUIEntryPart("add-posting", LedgerUIEntryAdd(
            id: "transaction-edit-add-posting", title: String(localized: "添加分录"),
            tap: LedgerUIFormAction { postings.append(EditableTransactionPosting(account: "", amount: "", currency: defaultCurrency)) })))
        parts.append(LedgerUIEntryPart("heading-metadata", LedgerUIEntryHeading(title: String(localized: "元数据"))))
        if !details.metadata.isEmpty { parts.append(LedgerUIEntryPart("metadata", metadataWell)) }
        parts.append(LedgerUIEntryPart("add-metadata", LedgerUIEntryAdd(
            id: "transaction-edit-add-metadata", title: String(localized: "添加字段"),
            tap: LedgerUIFormAction { details.metadata.append(.init()) })))
        return parts
    }

    // MARK: Details

    private var detailWell: LedgerUIEntryDetails {
        LedgerUIEntryDetails(rows: [
            .init(id: "transaction-edit-payee", title: String(localized: "商户"), value: details.payee, writes: true),
            .init(id: "transaction-edit-narration", title: String(localized: "说明"), value: details.narration, writes: true),
            .init(id: "transaction-edit-date", title: String(localized: "日期"), value: LedgerDateLabel.monthDay(details.date)),
            .init(id: "transaction-edit-tags", title: String(localized: "标签"),
                  value: details.tags.isEmpty ? String(localized: "无") : details.tags.map { "#" + $0 }.joined(separator: " ")),
        ], write: LedgerUIFormAction { edit in
            if edit.0 == "transaction-edit-payee" { details.payee = edit.1 } else { details.narration = edit.1 }
        }, open: LedgerUIFormAction { id in
            LedgerUI.endEditing()
            if id == "transaction-edit-date" { datePresented = true } else { tagsPresented = true }
        })
    }

    // MARK: Postings

    private var balanceText: (String, LedgerThemeToken)? {
        switch ManualEntryPostings.balance(postings) {
        case .balanced, .automatic: (String(localized: "已配平"), .income)
        case let .off(amounts): (String(localized: "还差 \(Self.text(amounts))"), .expense)
        case .unknown: nil
        }
    }

    private static func text(_ amounts: [String: Decimal]) -> String {
        amounts.sorted { $0.key < $1.key }
            .map { "\(ManualEntryView.amountText($0.value).replacingOccurrences(of: "-", with: "−")) \($0.key)" }
            .joined(separator: "，")
    }

    private func well(_ index: Int, _ posting: EditableTransactionPosting) -> LedgerUIPostingWell {
        let id = posting.id
        let blank = posting.amount.trimmingCharacters(in: .whitespaces).isEmpty
        var well = LedgerUIPostingWell(
            index: index, name: posting.account.isEmpty ? nil : ManualEntryView.label(posting.account, in: accounts), account: posting.account,
            amount: posting.amount, amountHint: automaticAmount(index) ?? String(localized: "自动"),
            currency: posting.currency, currencyHint: defaultCurrency, balances: blank, removable: postings.count > 2,
            choose: LedgerUIFormAction {
                LedgerUI.endEditing()
                accountTarget = Target(id: id)
            },
            writeAmount: LedgerUIFormAction { set(id, \.amount, $0) }, writeCurrency: LedgerUIFormAction { set(id, \.currency, $0) },
            cost: LedgerUIFormAction {
                LedgerUI.endEditing()
                costTarget = Target(id: id)
            },
            remove: LedgerUIFormAction {
                LedgerFeedback.light()
                LedgerUI.endEditing()
                postings.removeAll { $0.id == id }
            })
        if !blank, takesCost(posting) { well.costs = [Self.costText(posting), Self.priceText(posting)].compactMap(\.self) }
        return well
    }

    /// Anything but plain money of the ledger's own currency can have a cost
    /// or a price: a holding, a foreign currency.
    private func takesCost(_ posting: EditableTransactionPosting) -> Bool {
        posting.hasCostOrPrice || posting.currency.trimmingCharacters(in: .whitespaces).uppercased() != defaultCurrency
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

    // MARK: Metadata

    private var metadataWell: LedgerUIEntryMetadata {
        LedgerUIEntryMetadata(
            rows: details.metadata.map { .init(id: $0.id, key: $0.key, text: $0.text) },
            write: LedgerUIFormAction { edit in
                guard let index = details.metadata.firstIndex(where: { $0.id == edit.id }) else { return }
                details.metadata[index].key = edit.key
                details.metadata[index].text = edit.text
            },
            remove: LedgerUIFormAction { id in
                LedgerUI.endEditing()
                details.metadata.removeAll { $0.id == id }
            })
    }

    private func set(_ id: UUID, _ path: WritableKeyPath<EditableTransactionPosting, String>, _ value: String) {
        if let index = postings.firstIndex(where: { $0.id == id }) { postings[index][keyPath: path] = value }
    }

    /// By identity: a posting removed while its field ends editing must not
    /// write into its neighbour.
    private func binding(_ id: UUID, _ path: WritableKeyPath<EditableTransactionPosting, String>, default fallback: String) -> Binding<String> {
        Binding(
            get: { postings.first { $0.id == id }?[keyPath: path] ?? fallback },
            set: { value in if let index = postings.firstIndex(where: { $0.id == id }) { postings[index][keyPath: path] = value } })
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
            LedgerUIFormPage(style: .system, sections: [cost, price])
                .ledgerToast($errorMessage)
                .navigationTitle("成本与价格")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("完成", action: done) }
                }
        }
        .presentationDetents([.medium, .large])
    }

    private var cost: LedgerUIFormSection {
        guard let spec = posting.costSpec, !spec.isEmpty else {
            return LedgerUIFormSection(
                id: "cost", header: String(localized: "成本"), footer: String(localized: "买入持仓时的价格，之后按它计算盈亏。"),
                items: fields("cost", \.costKind, \.costAmount, \.costCurrency))
        }
        return LedgerUIFormSection(
            id: "cost", header: String(localized: "成本批次"), footer: String(localized: "按 Beancount 的写法填写；清空后可以改填金额。"),
            items: [.content(id: "cost-spec", LedgerUIFormField(
                id: "cost-spec", placeholder: "{100.00 CNY, 2026-01-02}", text: spec, kind: .code, mono: true,
                insets: NSDirectionalEdgeInsets(top: 15, leading: 20, bottom: 15, trailing: 20), change: write(\.costSpec)), ruled: true)])
    }

    private var price: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "price", header: String(localized: "价格"), footer: String(localized: "成交或兑换时的价格，例如外币的汇率。"),
            items: fields("price", \.priceKind, \.priceAmount, \.priceCurrency))
    }

    /// How it is priced, over the amount once it is.
    private func fields(_ id: String, _ kind: WritableKeyPath<EditableTransactionPosting, String?>,
                        _ amount: WritableKeyPath<EditableTransactionPosting, String?>,
                        _ currency: WritableKeyPath<EditableTransactionPosting, String?>) -> [LedgerUIFormItem] {
        let kinds = ["", "unit", "total"]
        let chosen = posting[keyPath: amount] == nil ? "" : posting[keyPath: kind] ?? "unit"
        let picker = LedgerUIFormPicker(
            label: String(localized: "计价方式"), titles: [String(localized: "无"), String(localized: "单价"), String(localized: "总价")],
            chosen: kinds.firstIndex(of: chosen) ?? -1,
            choose: LedgerUIFormAction { index in
                guard kinds.indices.contains(index) else { return }
                let value = kinds[index]
                posting[keyPath: kind] = value.isEmpty ? nil : value
                posting[keyPath: amount] = value.isEmpty ? nil : posting[keyPath: amount] ?? ""
                posting[keyPath: currency] = value.isEmpty ? nil : posting[keyPath: currency] ?? defaultCurrency
            })
        guard let written = posting[keyPath: amount] else { return [.content(id: "\(id)-kind", picker, ruled: true)] }
        return [
            .content(id: "\(id)-kind", picker, ruled: true),
            .content(id: "\(id)-money", LedgerUIFormMoney(
                amount: written, currency: posting[keyPath: currency] ?? "", usual: defaultCurrency,
                write: write(amount), name: write(currency)), ruled: true),
        ]
    }

    private func write(_ path: WritableKeyPath<EditableTransactionPosting, String?>) -> LedgerUIFormAction<String> {
        LedgerUIFormAction { posting[keyPath: path] = $0 }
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
