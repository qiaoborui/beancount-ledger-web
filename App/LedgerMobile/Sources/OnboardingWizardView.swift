import SwiftUI

/// 引导式新手开账向导：降低非技术用户使用 Beancount 的门槛，
/// 1 分钟内完成常用账户勾选、初始余额校准及分类定制，一键生成可用账本。
struct OnboardingWizardView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable {
        case welcome = 0
        case accounts = 1
        case categories = 2
        case summary = 3
    }

    @State private var currentStep: Step = .welcome
    @State private var ledgerName: String = String(localized: "我的账本")
    @State private var selectedCurrency: String = "CNY"

    // ── 账户选择状态 ──
    struct AccountDraft: Identifiable, Equatable {
        let id: String
        var name: String
        var account: String
        let icon: String
        let category: AccountTypeCategory
        var isSelected: Bool
        var initialBalance: String
        var isLiability: Bool
    }

    // Only the two wallets most bills come from start checked. Cards, 余额宝 and
    // the rest are created from the import page when a bill first uses them.
    @State private var accountDrafts: [AccountDraft] = [
        // 移动支付
        AccountDraft(id: "wechat_lq", name: String(localized: "微信零钱"), account: "Assets:Wallet:WeChat:LingQian", icon: "message.fill", category: .wallet, isSelected: true, initialBalance: "", isLiability: false),
        AccountDraft(id: "alipay_bal", name: String(localized: "支付宝余额"), account: "Assets:Wallet:Alipay:Balance", icon: "creditcard.and.123", category: .wallet, isSelected: true, initialBalance: "", isLiability: false),
        AccountDraft(id: "alipay_yeb", name: String(localized: "余额宝"), account: "Assets:Wallet:Alipay:YuEBao", icon: "chart.line.uptrend.xyaxis", category: .wallet, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "wechat_lqt", name: String(localized: "微信零钱通"), account: "Assets:Wallet:WeChat:LingQianTong", icon: "arrow.triangle.swap", category: .wallet, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "wallet_unionpay", name: String(localized: "云闪付"), account: "Assets:Wallet:UnionPay", icon: "creditcard", category: .wallet, isSelected: false, initialBalance: "", isLiability: false),

        // 银行储蓄卡
        AccountDraft(id: "bank_cmb", name: String(localized: "招商银行储蓄卡"), account: "Assets:Bank:CMB", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_icbc", name: String(localized: "工商银行储蓄卡"), account: "Assets:Bank:ICBC", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_ccb", name: String(localized: "建设银行储蓄卡"), account: "Assets:Bank:CCB", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_boc", name: String(localized: "中国银行储蓄卡"), account: "Assets:Bank:BOC", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_abc", name: String(localized: "农业银行储蓄卡"), account: "Assets:Bank:ABC", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_comm", name: String(localized: "交通银行储蓄卡"), account: "Assets:Bank:COMM", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),
        AccountDraft(id: "bank_psbc", name: String(localized: "邮政储蓄储蓄卡"), account: "Assets:Bank:PSBC", icon: "building.columns", category: .bank, isSelected: false, initialBalance: "", isLiability: false),

        // 信用卡与信用消费
        AccountDraft(id: "credit_cmb", name: String(localized: "招行信用卡"), account: "Liabilities:CreditCard:CMB", icon: "creditcard.fill", category: .credit, isSelected: false, initialBalance: "", isLiability: true),
        AccountDraft(id: "credit_icbc", name: String(localized: "工行信用卡"), account: "Liabilities:CreditCard:ICBC", icon: "creditcard.fill", category: .credit, isSelected: false, initialBalance: "", isLiability: true),
        AccountDraft(id: "credit_huabei", name: String(localized: "蚂蚁花呗"), account: "Liabilities:CreditCard:Huabei", icon: "hand.tap", category: .credit, isSelected: false, initialBalance: "", isLiability: true),
        AccountDraft(id: "credit_baitiao", name: String(localized: "京东白条"), account: "Liabilities:CreditCard:Baitiao", icon: "cart.fill", category: .credit, isSelected: false, initialBalance: "", isLiability: true),
        AccountDraft(id: "credit_meituan", name: String(localized: "美团月付"), account: "Liabilities:CreditCard:MeituanYuefu", icon: "fork.knife", category: .credit, isSelected: false, initialBalance: "", isLiability: true),

        // 现金
        AccountDraft(id: "cash_cny", name: String(localized: "人民币现金"), account: "Assets:Cash:CNY", icon: "banknote", category: .cash, isSelected: false, initialBalance: "", isLiability: false)
    ]

    // ── 分类选择状态（基于全面预设字典动态初始化）──
    struct CategoryDraft: Identifiable, Equatable {
        let id: String
        let name: String
        let account: String
        let icon: String
        let kind: CategoryKind
        let detail: String
        var isSelected: Bool
    }

    @State private var categoryDrafts: [CategoryDraft] = CategoryPresets.sections.map { section in
        let subnames = section.items.map(\.name).joined(separator: String(localized: "、"))
        let isRecommended = Self.recommended.contains(section.id)
        return CategoryDraft(
            id: section.id,
            name: section.name,
            account: section.rootAccount,
            icon: section.icon,
            kind: section.kind,
            detail: subnames,
            isSelected: isRecommended
        )
    }

    @State private var selectedCategoryTab: CategoryKind = .expense
    @State private var isCreating = false
    @State private var customAccountName = ""
    @State private var customAccountCategory: AccountTypeCategory = .bank
    @State private var showingAddCustomAccount = false
    @State private var showingInstitutionPicker = false

    // 财务期初统计计算
    private var totalAssetBalance: Decimal {
        accountDrafts.filter { $0.isSelected && !$0.isLiability }.reduce(Decimal.zero) { sum, draft in
            let raw = draft.initialBalance.trimmingCharacters(in: .whitespacesAndNewlines)
            let val = Decimal(string: raw) ?? 0
            return sum + max(val, 0)
        }
    }

    private var totalLiabilityBalance: Decimal {
        accountDrafts.filter { $0.isSelected && $0.isLiability }.reduce(Decimal.zero) { sum, draft in
            let raw = draft.initialBalance.trimmingCharacters(in: .whitespacesAndNewlines)
            let val = Decimal(string: raw) ?? 0
            return sum + max(val, 0)
        }
    }

    private var netWorth: Decimal {
        totalAssetBalance - totalLiabilityBalance
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 顶部步骤进度条 — `.rail`：四等分，已完成为 ink，其余为 rule-strong
                OnboardingRail(current: currentStep.rawValue, total: Step.allCases.count)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)

                // 步骤内容容器
                TabView(selection: $currentStep) {
                    welcomeStepView.tag(Step.welcome)
                    accountsStepView.tag(Step.accounts)
                    categoriesStepView.tag(Step.categories)
                    summaryStepView.tag(Step.summary)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ledgerAnimation(LedgerMotion.stage, value: currentStep)

                // 底部导航栏
                bottomBar
            }
            .background(BalancedPalette.page.ignoresSafeArea())
            .navigationTitle(navigationTitleForCurrentStep)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if currentStep == .welcome {
                        Button("取消") { dismiss() }
                            .disabled(isCreating)
                    } else {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                        }
                        .disabled(isCreating)
                        .accessibilityLabel("取消")
                    }
                }
                if currentStep != .welcome {
                    ToolbarItem(placement: .confirmationAction) {
                        Text("\(currentStep.rawValue + 1) / \(Step.allCases.count)")
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.meta)
                    }
                }
            }
            .sheet(isPresented: $showingAddCustomAccount) {
                addCustomAccountSheet
            }
            .sheet(isPresented: $showingInstitutionPicker) {
                InstitutionPickerSheet(
                    onSelect: { preset in
                        if let idx = accountDrafts.firstIndex(where: { $0.account == preset.defaultAccount }) {
                            accountDrafts[idx].isSelected = true
                        } else {
                            let newDraft = AccountDraft(
                                id: preset.id,
                                name: preset.name,
                                account: preset.defaultAccount,
                                icon: preset.icon,
                                category: preset.category,
                                isSelected: true,
                                initialBalance: "",
                                isLiability: preset.category.isLiability
                            )
                            accountDrafts.append(newDraft)
                        }
                    },
                    onSelectCustom: {
                        showingAddCustomAccount = true
                    }
                )
            }
            .overlay {
                if isCreating {
                    ZStack {
                        Color.black.opacity(0.2).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(BalancedPalette.fill)
                            Text("正在生成并校验账本...")
                                .balancedFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.ink)
                        }
                        .padding(28)
                        .background(BalancedPalette.page)
                    }
                }
            }
        }
    }

    private var navigationTitleForCurrentStep: String {
        switch currentStep {
        case .welcome: String(localized: "开账")
        case .accounts: String(localized: "选择账户")
        case .categories: String(localized: "选择分类")
        case .summary: String(localized: "核对期初")
        }
    }

    /// A step's page, whose parts are in line with the page's margins.
    private func page(_ identifier: String, top: CGFloat = 2, _ parts: [LedgerUICardPart]) -> some View {
        LedgerUICardFormPage(identifier: identifier, margin: 20, top: top, bottom: 48, parts: parts)
    }

    private func words(_ id: String, _ text: String, size: CGFloat = LedgerType.note, token: LedgerThemeToken = .meta, strong: Bool = false,
                       gap: CGFloat = 0) -> LedgerUICardPart {
        .content(id: id, LedgerUIFormWords(text: text, token: token, insets: .zero, size: size, strong: strong), gap: gap)
    }

    // MARK: - 步骤 1: 起名字与货币（d02）
    private var welcomeStepView: some View {
        let currencies = AccountPresets.commonCurrencies
        return page("wizard-welcome", top: 6, [
            words("title", String(localized: "先给它起个名字"), size: LedgerType.title, token: .ink, strong: true),
            words("about", String(localized: "账本是磁盘上的一个文件夹。名字只影响这里的显示，文件名之后随时可以改。"), gap: 8),
            words("name-label", String(localized: "账本名称"), gap: 24),
            .content(id: "name", LedgerUIFormField(
                id: "wizard-name", placeholder: String(localized: "账本名称"), text: ledgerName, underlined: true,
                insets: NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0), change: LedgerUIFormAction { ledgerName = $0 })),
            .content(id: "currency-label", LedgerUIWizardLabel(text: String(localized: "记账货币")), gap: 16),
            .content(id: "currency", LedgerUIWizardChoices(
                lines: currencies.map { .init(id: "wizard-currency-\($0)", title: currencyName(for: $0), code: "\($0) · \(currencySymbol(for: $0))") },
                chosen: currencies.firstIndex(of: selectedCurrency), choose: LedgerUIFormAction { selectedCurrency = currencies[$0] })),
            words("currency-note", String(localized: "这是估值货币。其它币种按录入当日的汇率折算到它。"), gap: 10),
        ])
    }

    private func currencyName(for currency: String) -> String {
        switch currency {
        case "CNY": String(localized: "人民币")
        case "USD": String(localized: "美元")
        case "JPY": String(localized: "日元")
        case "HKD": String(localized: "港币")
        case "EUR": String(localized: "欧元")
        case "GBP": String(localized: "英镑")
        default: currency
        }
    }

    // MARK: - 步骤 2: 常用账户与期初余额（d03）
    private var accountsStepView: some View { page("wizard-accounts", accountParts) }

    private var accountParts: [LedgerUICardPart] {
        let count = accountDrafts.filter(\.isSelected).count
        var parts = [words("count", String(localized: "已勾选 \(count) 个。填了余额的账户会在 accounts.bean 里生成一条 open 加上期初 balance 断言。"))]
        parts += accountSection("wallet", title: String(localized: "移动支付"), gap: 10) { $0.category == .wallet }
        parts += accountSection("bank", title: String(localized: "银行储蓄卡"), showsMore: true) { $0.category == .bank }
        parts += accountSection("credit", title: String(localized: "信用卡与信用消费 (负债)"), showsMore: true) { $0.isLiability }
        parts.append(words("credit-note", String(localized: "信用卡填的是当前待还欠款（已还清请留空）。切勿填写信用总额度，避免净资产被扣减。"), gap: 2))
        parts += accountSection("cash", title: String(localized: "现钞与备用金"), gap: 8) { $0.category == .cash }
        let add = LedgerUIWizardLinks.Link(id: "wizard-add-account", title: String(localized: "添加其他自定义账户…"),
                                           tap: LedgerUIFormAction { showingAddCustomAccount = true })
        parts.append(.content(id: "add", LedgerUIWizardLinks(links: [add], size: LedgerType.body, token: .ink, least: 44)))
        parts.append(words("empty-note", String(localized: "没填余额的账户只生成 open，之后第一次对账再补。"), gap: 6))
        return parts
    }

    private func accountSection(_ id: String, title: String, showsMore: Bool = false, gap: CGFloat = 0,
                                _ holds: (AccountDraft) -> Bool) -> [LedgerUICardPart] {
        let drafts = accountDrafts.filter(holds)
        let head = LedgerUICardPart.content(id: id, LedgerUIWizardHead(
            title: title, count: "\(drafts.filter(\.isSelected).count) / \(drafts.count)", more: showsMore ? "wizard-more-\(id)" : nil,
            open: LedgerUIFormAction { showingInstitutionPicker = true }), gap: gap)
        return [head] + drafts.map { draft -> LedgerUICardPart in
            .content(id: "account-\(draft.id)", LedgerUIWizardAccount(
                id: draft.id, name: draft.name, account: draft.account, on: draft.isSelected, symbol: currencySymbol(for: selectedCurrency),
                prompt: draft.isLiability ? String(localized: "待还欠款") : String(localized: "期初余额"), balance: draft.initialBalance,
                toggle: LedgerUIFormAction { change(draft.id) { $0.isSelected.toggle() } },
                write: LedgerUIFormAction { text in change(draft.id) { $0.initialBalance = text } }))
        }
    }

    private func change(_ id: String, _ edit: (inout AccountDraft) -> Void) {
        guard let index = accountDrafts.firstIndex(where: { $0.id == id }) else { return }
        edit(&accountDrafts[index])
    }

    // MARK: - 步骤 3: 收支分类
    private static let recommended: Set<String> = [
        "exp_food", "exp_daily", "exp_transport", "exp_home", "exp_fun", "exp_health", "inc_career", "inc_invest",
    ]

    private var categoriesStepView: some View { page("wizard-categories", top: 0, categoryParts) }

    private var categoryParts: [LedgerUICardPart] {
        func count(_ kind: CategoryKind) -> Int { categoryDrafts.filter { $0.kind == kind && $0.isSelected }.count }
        let (expenses, incomes) = (count(.expense), count(.income))
        let tabs = LedgerUIWizardTabs(tabs: [
            .init(id: "wizard-expense", title: String(localized: "支出分类 (\(expenses))")),
            .init(id: "wizard-income", title: String(localized: "收入分类 (\(incomes))")),
        ], chosen: selectedCategoryTab == .expense ? 0 : 1, choose: LedgerUIFormAction { selectedCategoryTab = $0 == 0 ? .expense : .income })
        let links = LedgerUIWizardLinks(links: [
            .init(id: "wizard-recommended", title: String(localized: "推荐常用"), tap: LedgerUIFormAction { selectRecommended() }),
            .init(id: "wizard-all", title: String(localized: "全选"), tap: LedgerUIFormAction { selectShown(true) }),
            .init(id: "wizard-none", title: String(localized: "清空"), tap: LedgerUIFormAction { selectShown(false) }),
        ])
        var parts: [LedgerUICardPart] = [.content(id: "tabs", tabs), .content(id: "links", links, gap: 10)]
        for (index, draft) in categoryDrafts.filter({ $0.kind == selectedCategoryTab }).enumerated() {
            parts.append(.content(id: "category-\(draft.id)", LedgerUIWizardCategory(
                id: draft.id, name: draft.name, account: draft.account, detail: draft.detail, on: draft.isSelected,
                toggle: LedgerUIFormAction { toggleCategory(draft.id) }), gap: index == 0 ? 4 : 0))
        }
        return parts
    }

    private func toggleCategory(_ id: String) {
        guard let index = categoryDrafts.firstIndex(where: { $0.id == id }) else { return }
        categoryDrafts[index].isSelected.toggle()
    }

    private func selectRecommended() {
        for index in categoryDrafts.indices { categoryDrafts[index].isSelected = Self.recommended.contains(categoryDrafts[index].id) }
    }

    private func selectShown(_ selected: Bool) {
        for index in categoryDrafts.indices where categoryDrafts[index].kind == selectedCategoryTab { categoryDrafts[index].isSelected = selected }
    }

    // MARK: - 步骤 4: 命名与确认开账（透明展示资产负债与净资产）
    private var summaryStepView: some View {
        let filled = accountDrafts.filter { $0.isSelected && !$0.initialBalance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        return page("wizard-summary", [
            words("about", String(localized: "你填了 \(filled) 个账户的余额。加起来应当等于你的净值——这是这张表唯一要说的话。")),
            .content(id: "sums", LedgerUIWizardSums(lines: [
                .init(label: String(localized: "资产"), minorUnits: minorUnits(totalAssetBalance)),
                .init(label: String(localized: "负债"), minorUnits: minorUnits(totalLiabilityBalance), token: totalLiabilityBalance > 0 ? .expense : .ink),
            ], total: .init(label: String(localized: "净值"), minorUnits: minorUnits(netWorth)), currency: selectedCurrency, visible: session.amountsVisible), gap: 16),
            .content(id: "file-label", LedgerUIWizardLabel(text: String(localized: "将写入 accounts.bean"))),
            .content(id: "file", LedgerUIWizardCode(text: accountsBeanPreview)),
            words("file-note", String(localized: "余额会写成 balance 断言放在同一天。之后每次改动都要通过 bean-check 才会落盘。"), gap: 10),
        ])
    }

    private func minorUnits(_ amount: Decimal) -> Int {
        NSDecimalNumber(decimal: amount * 100).intValue
    }

    /// A preview of the `open` directives the wizard will write — mirrors
    /// the `将写入 accounts.bean` band in d04, truncated to the selected
    /// accounts so the preview stays proportionate to what will be created.
    private var accountsBeanPreview: String {
        let lines = accountDrafts.filter(\.isSelected).prefix(6).map { draft in
            "2000-01-01 open \(draft.account) \(selectedCurrency)"
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 底部操作栏
    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if currentStep != .welcome {
                    Button("上一步") {
                        if let prev = Step(rawValue: currentStep.rawValue - 1) {
                            currentStep = prev
                        }
                    }
                    .buttonStyle(.balanced(.quiet))
                    .frame(width: 96)
                }

                Button(currentStep == .summary ? "创建账本" : "下一步") {
                    if currentStep == .summary {
                        confirmAndCreateLedger()
                    } else {
                        if let next = Step(rawValue: currentStep.rawValue + 1) {
                            currentStep = next
                        }
                    }
                }
                .buttonStyle(.balanced(.primary))
                .disabled(isCreating || (currentStep == .summary && ledgerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }

            if currentStep == .welcome {
                Button("我有已有账本？导入文件夹或从 Git 添加") {
                    dismiss()
                }
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.meta)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
        .background(BalancedPalette.page)
    }

    // MARK: - 创建账本执行逻辑
    private func confirmAndCreateLedger() {
        guard !isCreating else { return }
        isCreating = true

        let selectedAccounts = accountDrafts.filter(\.isSelected).map { draft in
            OnboardingAccountSelection(
                name: draft.name,
                account: draft.account,
                currency: selectedCurrency,
                initialBalance: draft.initialBalance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft.initialBalance,
                isLiability: draft.isLiability
            )
        }

        let selectedCategories = categoryDrafts.filter(\.isSelected).map { draft in
            OnboardingCategorySelection(
                name: draft.name,
                account: draft.account,
                currency: selectedCurrency
            )
        }

        Task {
            await session.createCustomLocalLedger(
                name: ledgerName.trimmingCharacters(in: .whitespacesAndNewlines),
                currency: selectedCurrency,
                accounts: selectedAccounts,
                categories: selectedCategories
            )
            isCreating = false
            if session.phase == .ready {
                dismiss()
            }
        }
    }

    // MARK: - 添加自定义账户弹窗
    private var addCustomAccountSheet: some View {
        NavigationStack {
            LedgerUIFormPage(style: .plain, sections: [
                LedgerUIFormSection(id: "name", header: String(localized: "账户名称"), items: [
                    .content(id: "name", LedgerUIFormField(
                        id: "wizard-account-name", placeholder: String(localized: "例如：招行二类卡、现金钱包"), text: customAccountName,
                        change: LedgerUIFormAction { customAccountName = $0 }), ruled: true),
                ]).listed,
                LedgerUIFormSection(id: "type", header: String(localized: "账户类型"), items: [
                    .row(LedgerUIFormRow(
                        id: "wizard-account-type", title: String(localized: "类型"),
                        end: .picker(AccountTypeCategory.allCases.map(\.title), chosen: AccountTypeCategory.allCases.firstIndex(of: customAccountCategory) ?? 0),
                        choose: LedgerUIFormAction { customAccountCategory = AccountTypeCategory.allCases[$0] })),
                ]).listed,
            ])
            .navigationTitle("添加账户")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingAddCustomAccount = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let trimmed = customAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        let path = BeancountNaming.buildAccountPath(
                            category: customAccountCategory,
                            preset: nil,
                            customName: trimmed,
                            detail: ""
                        )
                        let newDraft = AccountDraft(
                            id: UUID().uuidString,
                            name: trimmed,
                            account: path,
                            icon: customAccountCategory.defaultIcon,
                            category: customAccountCategory,
                            isSelected: true,
                            initialBalance: "",
                            isLiability: customAccountCategory.isLiability
                        )
                        accountDrafts.append(newDraft)
                        customAccountName = ""
                        showingAddCustomAccount = false
                    }
                    .disabled(customAccountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func currencySymbol(for currency: String) -> String {
        switch currency {
        case "CNY", "JPY": "¥"
        case "USD": "$"
        case "HKD": "HK$"
        case "EUR": "€"
        case "GBP": "£"
        default: currency
        }
    }
}

/// `.rail` — four equal 2px segments, `--ink` for a completed step and
/// `--rule-strong` for the rest. Replaces a numbered step indicator because it
/// says both where you are and how much is left.
private struct OnboardingRail: View {
    let current: Int
    let total: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<total, id: \.self) { index in
                Rectangle()
                    .fill(index <= current ? BalancedPalette.ink : BalancedPalette.ruleStrong)
                    .frame(height: 2)
            }
        }
    }
}
