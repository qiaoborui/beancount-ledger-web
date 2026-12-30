import SwiftUI

struct AddAccountView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: AccountTypeCategory = .bank
    /// A built-in preset is an optional template; a new account starts as the
    /// person's own institution.
    @State private var selectedPreset: AccountPresetItem?
    @State private var isCustom = true
    @State private var customCode: String = ""
    @State private var showingInstitutionPicker = false

    @State private var customName: String = ""
    @State private var accountDetail: String = ""
    @State private var currency: String = "CNY"
    @State private var openingBalance: String = ""
    @State private var useLedgerInceptionDate: Bool = true
    @State private var openDate: Date = Date()

    // 高级选项
    @State private var showAdvanced: Bool = false
    @State private var isCustomPathEdited: Bool = false
    @State private var manualAccountPath: String = ""

    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String? = nil

    private var availableCurrencies: [String] {
        var list = AccountPresets.commonCurrencies
        if let ledgerCurrencies = session.ledger?.commodities {
            for c in ledgerCurrencies where !list.contains(c) {
                list.append(c)
            }
        }
        return list
    }

    private var customSpec: CustomAccountSpec {
        CustomAccountSpec(category: selectedCategory, institution: customName, detail: accountDetail, code: customCode)
    }

    private var effectiveName: String {
        if isCustom {
            return customSpec.alias
        }
        if let preset = selectedPreset {
            let detail = accountDetail.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? preset.name : "\(preset.name) (\(detail))"
        }
        return customName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var calculatedAccountPath: String {
        if isCustomPathEdited && !manualAccountPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return manualAccountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if isCustom { return customSpec.accountPath }
        return BeancountNaming.buildAccountPath(
            category: selectedCategory,
            preset: isCustom ? nil : selectedPreset,
            customName: customName,
            detail: accountDetail
        )
    }

    private var isPathValid: Bool {
        BeancountNaming.isValidAccountPath(calculatedAccountPath)
    }

    private var canSubmit: Bool {
        !effectiveName.isEmpty && isPathValid && !isSubmitting
    }

    private var dateString: String {
        if useLedgerInceptionDate {
            return "1970-01-01"
        }
        // Gregorian/POSIX: a Buddhist or Japanese system calendar would
        // otherwise write years like 2569 into the `open` directive.
        return LedgerDateRange.format(openDate)
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, parts: parts)
            .ledgerToast($errorMessage)
            .navigationTitle("新建账户")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "正在保存..." : "保存") {
                        Task { await submit() }
                    }
                    .disabled(!canSubmit)
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingInstitutionPicker) {
                InstitutionPickerSheet(
                    onSelect: { preset in
                        selectedPreset = preset
                        selectedCategory = preset.category
                        isCustom = false
                        isCustomPathEdited = false
                        if let suggested = preset.suggestedCurrency {
                            currency = suggested
                        }
                    },
                    onSelectCustom: {
                        isCustom = true
                        selectedPreset = nil
                        isCustomPathEdited = false
                    }
                )
            }
            .onChange(of: selectedCategory) { _, newCategory in
                // A template of another type no longer fits; the person's own
                // institution carries over.
                if let preset = selectedPreset, preset.category != newCategory {
                    selectedPreset = nil
                    isCustom = true
                }
                isCustomPathEdited = false
            }
            .onAppear {
                if let ledgerCurrency = session.ledger?.valuationCurrency {
                    currency = ledgerCurrency
                }
            }
        }
    }

    // MARK: The page's cards

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .label(String(localized: "账户类型")), categoryCard,
            .label(String(localized: "机构与银行")), institutionCard,
            .label(String(localized: "余额与币种")), balanceCard,
            .note(id: "balance-note", selectedCategory.isLiability
                ? String(localized: "仅需录入当前未还账单欠款，如已还清或无欠款请留空。切勿填写信用总额度。")
                : String(localized: "填写当前卡内金额将自动通过期初余额（Equity:Opening-Balances）配平。如不确定可留空。")),
            words("date-note", String(localized: "推荐使用账本起始生效 (1970-01-01)，避免后续补录历史账单时因交易先于开户日期而触发 Beancount 校验冲突。"), .meta, gap: 4),
        ]
        if !effectiveName.isEmpty, !isPathValid { parts.append(words("path-error", String(localized: "路径无效"), .expense, gap: 8)) }
        parts.append(.content(id: "advanced", LedgerUIAccountPath(
            open: showAdvanced, path: calculatedAccountPath, name: effectiveName, edited: isCustomPathEdited,
            toggle: LedgerUIFormAction { showAdvanced.toggle() },
            write: LedgerUIFormAction { path in
                manualAccountPath = path
                isCustomPathEdited = true
            },
            restore: LedgerUIFormAction {
                isCustomPathEdited = false
                manualAccountPath = ""
            }), gap: 14))
        return parts
    }

    private func words(_ id: String, _ text: String, _ token: LedgerThemeToken, gap: CGFloat) -> LedgerUICardPart {
        .content(id: id, LedgerUIFormWords(text: text, token: token, insets: NSDirectionalEdgeInsets(
            top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)), gap: gap)
    }

    /// The mark of a row that opens a menu in place.
    private static let menuMark = LedgerUICardEntry.Mark(symbol: "chevron.up.chevron.down", size: 11, strong: true, token: .edge)

    private var categoryCard: LedgerUICardPart {
        let all = AccountTypeCategory.allCases
        return .card(id: "category", [.entry(LedgerUICardEntry(
            id: "add-account-category", symbol: selectedCategory.defaultIcon, title: selectedCategory.title, mark: Self.menuMark,
            menu: all.map(\.title), menuSymbols: all.map(\.defaultIcon), chosen: all.firstIndex(of: selectedCategory),
            choose: LedgerUIFormAction { selectedCategory = all[$0] }))])
    }

    private var institutionCard: LedgerUICardPart {
        let preset = isCustom ? nil : selectedPreset
        var items: [LedgerUICardItem] = [.entry(LedgerUICardEntry(
            id: "add-account-template", symbol: preset?.icon ?? "square.and.pencil", title: preset?.name ?? String(localized: "自建机构"),
            detail: preset?.defaultAccount ?? String(localized: "输入任意银行、钱包或券商，不限国家与币种"),
            value: preset == nil ? String(localized: "用模板") : String(localized: "更换"), token: .meta, strong: false, chevron: true, spacing: 8,
            tap: LedgerUIFormAction { showingInstitutionPicker = true }, small: true))]
        if isCustom { items.append(name("add-account-institution", String(localized: "机构名称"), String(localized: "如：Demo Bank、房东押金"), $customName)) }
        items.append(name("add-account-detail", String(localized: "账户备注"), String(localized: "选填，如：尾号 8888"), $accountDetail))
        if isCustom { items.append(name("add-account-code", String(localized: "账户代码"), String(localized: "选填，留空按名称生成"), $customCode)) }
        return .card(id: "institution", items)
    }

    /// A name the generated path follows: editing one takes the path back
    /// from a hand-written value.
    private func name(_ id: String, _ title: String, _ prompt: String, _ text: Binding<String>) -> LedgerUICardItem {
        .field(LedgerUICardField(id: id, title: title, control: .text(text.wrappedValue, placeholder: prompt, kind: .code), bar: false,
                                 write: LedgerUIFormAction { written in
                                     guard written != text.wrappedValue else { return }
                                     text.wrappedValue = written
                                     isCustomPathEdited = false
                                 }))
    }

    private var balanceCard: LedgerUICardPart {
        let currencies = availableCurrencies
        var items: [LedgerUICardItem] = [
            .entry(LedgerUICardEntry(
                id: "add-account-currency", title: String(localized: "主要币种"), value: currency, strong: false, mark: Self.menuMark, spacing: 8,
                menu: currencies, chosen: currencies.firstIndex(of: currency), stacked: true, choose: LedgerUIFormAction { currency = currencies[$0] })),
            .field(LedgerUICardField(
                id: "add-account-balance", title: selectedCategory.isLiability ? String(localized: "当前待还欠款") : String(localized: "当前账户余额"),
                control: .text(openingBalance, placeholder: "0.00", kind: .amount), bar: false, write: LedgerUIFormAction { openingBalance = $0 })),
            .field(LedgerUICardField(id: "add-account-inception", title: String(localized: "账本起始日生效 (推荐)"), control: .toggle(useLedgerInceptionDate),
                                     set: LedgerUIFormAction { useLedgerInceptionDate = $0 })),
        ]
        if !useLedgerInceptionDate {
            items.append(.field(LedgerUICardField(id: "add-account-date", title: String(localized: "生效日期"), control: .date(openDate),
                                                  pick: LedgerUIFormAction { openDate = $0 })))
        }
        return .card(id: "balance", items)
    }

    private func submit() async {
        guard canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            try await session.addAccount(
                account: calculatedAccountPath,
                alias: effectiveName,
                currency: currency,
                date: dateString,
                openingBalance: openingBalance.isEmpty ? nil : openingBalance
            )
            LedgerFeedback.selection()
            dismiss()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}
