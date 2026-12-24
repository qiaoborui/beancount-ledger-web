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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) {
                            self.errorMessage = nil
                        }
                        .padding(.bottom, 8)
                    }
                    categorySection
                    institutionSection
                    balanceSection
                    advancedSection
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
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
            .onAppear {
                if let ledgerCurrency = session.ledger?.valuationCurrency {
                    currency = ledgerCurrency
                }
            }
        }
    }

    @ViewBuilder
    private var categorySection: some View {
        LedgerCardLabel(text: String(localized: "账户类型"))
        LedgerCard {
            Menu {
                Picker("账户类型", selection: $selectedCategory) {
                    ForEach(AccountTypeCategory.allCases) { category in
                        Label(category.title, systemImage: category.defaultIcon).tag(category)
                    }
                }
            } label: {
                LedgerCardRow(systemImage: selectedCategory.defaultIcon, title: selectedCategory.title) { menuMark }
            }
            .buttonStyle(LedgerCardPressStyle())
            .accessibilityIdentifier("add-account-category")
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
    }

    @ViewBuilder
    private var institutionSection: some View {
        let preset = isCustom ? nil : selectedPreset
        LedgerCardLabel(text: String(localized: "机构与银行"))
        LedgerCard {
            Button { showingInstitutionPicker = true } label: {
                LedgerCardRow(systemImage: preset?.icon ?? "square.and.pencil",
                              title: preset?.name ?? String(localized: "自建机构"),
                              detail: preset?.defaultAccount ?? String(localized: "输入任意银行、钱包或券商，不限国家与币种")) {
                    HStack(spacing: 8) {
                        Text(preset == nil ? "用模板" : "更换")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        LedgerCardChevron()
                    }
                }
            }
            .buttonStyle(LedgerCardPressStyle())
            .accessibilityIdentifier("add-account-template")
            if isCustom {
                LedgerCardField(title: String(localized: "机构名称")) {
                    nameField("如：Demo Bank、房东押金", text: $customName)
                        .accessibilityIdentifier("add-account-institution")
                }
            }
            LedgerCardField(title: String(localized: "账户备注")) {
                nameField("选填，如：尾号 8888", text: $accountDetail)
            }
            if isCustom {
                LedgerCardField(title: String(localized: "账户代码")) {
                    nameField("选填，留空按名称生成", text: $customCode)
                        .accessibilityIdentifier("add-account-code")
                }
            }
        }
    }

    @ViewBuilder
    private var balanceSection: some View {
        LedgerCardLabel(text: String(localized: "余额与币种"))
        LedgerCard {
            Menu {
                Picker("主要币种", selection: $currency) {
                    ForEach(availableCurrencies, id: \.self) { Text($0).tag($0) }
                }
            } label: {
                LedgerCardField(title: String(localized: "主要币种")) {
                    HStack(spacing: 8) {
                        Text(currency).foregroundStyle(BalancedPalette.ink)
                        menuMark
                    }
                }
            }
            .buttonStyle(LedgerCardPressStyle())
            LedgerCardField(title: selectedCategory.isLiability ? String(localized: "当前待还欠款") : String(localized: "当前账户余额")) {
                TextField("0.00", text: $openingBalance)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityIdentifier("add-account-balance")
            }
            LedgerCardField(title: String(localized: "账本起始日生效 (推荐)")) {
                Toggle("账本起始日生效 (推荐)", isOn: $useLedgerInceptionDate).labelsHidden()
            }
            if !useLedgerInceptionDate {
                LedgerCardField(title: String(localized: "生效日期")) {
                    DatePicker("生效日期", selection: $openDate, displayedComponents: .date).labelsHidden().recurringControlSize()
                }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            if selectedCategory.isLiability {
                Text("仅需录入当前未还账单欠款，如已还清或无欠款请留空。切勿填写信用总额度。")
            } else {
                Text("填写当前卡内金额将自动通过期初余额（Equity:Opening-Balances）配平。如不确定可留空。")
            }
            Text("推荐使用账本起始生效 (1970-01-01)，避免后续补录历史账单时因交易先于开户日期而触发 Beancount 校验冲突。")
        }
        .balancedFont(size: LedgerType.note)
        .foregroundStyle(BalancedPalette.meta)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var advancedSection: some View {
        if !effectiveName.isEmpty, !isPathValid {
            Text("路径无效").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                .padding(.horizontal, LedgerSpace.card).padding(.top, 8)
        }
        LedgerCard(padding: 14) {
            DisclosureGroup("高级：Beancount 路径规范", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Beancount 路径", text: Binding(
                        get: { calculatedAccountPath },
                        set: { newValue in
                            manualAccountPath = newValue
                            isCustomPathEdited = true
                        }
                    ))
                    .balancedMono(size: LedgerType.note)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))

                    HStack {
                        Text("中文别名 (alias):").foregroundStyle(BalancedPalette.meta)
                        Text(effectiveName.isEmpty ? String(localized: "（空）") : effectiveName)
                            .fontWeight(.medium).foregroundStyle(BalancedPalette.ink)
                    }
                    .balancedFont(size: LedgerType.note)

                    if isCustomPathEdited {
                        Button("恢复自动生成路径") {
                            isCustomPathEdited = false
                            manualAccountPath = ""
                        }
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(minHeight: 44)
                    }
                }
                .padding(.top, 10)
            }
            .balancedFont(size: LedgerType.note)
            .foregroundStyle(BalancedPalette.secondary)
        }
        .padding(.top, 14)
    }

    /// The mark of a row that opens a menu in place.
    private var menuMark: some View {
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(BalancedPalette.edge)
            .accessibilityHidden(true)
    }

    /// A name the generated path follows: editing one takes the path back
    /// from a hand-written value.
    private func nameField(_ prompt: LocalizedStringKey, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .multilineTextAlignment(.trailing)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: text.wrappedValue) { _, _ in isCustomPathEdited = false }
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
