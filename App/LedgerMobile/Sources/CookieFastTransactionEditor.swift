import SwiftUI
import UIKit

enum CookieEntryKind: String, CaseIterable, Identifiable {
    case expense = "支出"
    case income = "收入"
    case transfer = "转账"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .expense: String(localized: "支出")
        case .income: String(localized: "收入")
        case .transfer: String(localized: "转账")
        }
    }

    var themeColor: Color {
        switch self {
        case .expense: LedgerPalette.expense
        case .income: LedgerPalette.income
        case .transfer: LedgerPalette.cobalt
        }
    }
}

struct CookieCategoryItem: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
    let color: Color
    let defaultAccountPrefix: String

    static let expenseCategories: [CookieCategoryItem] = [
        CookieCategoryItem(id: "food", name: String(localized: "餐饮"), icon: "fork.knife", color: Color(red: 0.96, green: 0.55, blue: 0.18), defaultAccountPrefix: "Expenses:Food"),
        CookieCategoryItem(id: "transport", name: String(localized: "交通"), icon: "car.fill", color: Color(red: 0.16, green: 0.54, blue: 0.95), defaultAccountPrefix: "Expenses:Transport"),
        CookieCategoryItem(id: "shopping", name: String(localized: "购物"), icon: "bag.fill", color: Color(red: 0.92, green: 0.32, blue: 0.55), defaultAccountPrefix: "Expenses:Shopping"),
        CookieCategoryItem(id: "daily", name: String(localized: "居家日常"), icon: "house.fill", color: Color(red: 0.12, green: 0.66, blue: 0.72), defaultAccountPrefix: "Expenses:Housing"),
        CookieCategoryItem(id: "digital", name: String(localized: "数码电子"), icon: "antenna.radiowaves.left.and.right", color: Color(red: 0.35, green: 0.45, blue: 0.88), defaultAccountPrefix: "Expenses:Digital"),
        CookieCategoryItem(id: "entertainment", name: String(localized: "休闲娱乐"), icon: "popcorn.fill", color: Color(red: 0.65, green: 0.36, blue: 0.88), defaultAccountPrefix: "Expenses:Entertainment"),
        CookieCategoryItem(id: "health", name: String(localized: "医疗健康"), icon: "heart.fill", color: Color(red: 0.92, green: 0.28, blue: 0.28), defaultAccountPrefix: "Expenses:Health"),
        CookieCategoryItem(id: "education", name: String(localized: "学习提升"), icon: "book.fill", color: Color(red: 0.72, green: 0.48, blue: 0.28), defaultAccountPrefix: "Expenses:Education"),
        CookieCategoryItem(id: "other", name: String(localized: "其它支出"), icon: "cart.fill", color: Color(red: 0.95, green: 0.45, blue: 0.22), defaultAccountPrefix: "Expenses:Other")
    ]

    static let incomeCategories: [CookieCategoryItem] = [
        CookieCategoryItem(id: "salary", name: String(localized: "工资薪水"), icon: "banknote.fill", color: Color(red: 0.12, green: 0.68, blue: 0.36), defaultAccountPrefix: "Income:Salary"),
        CookieCategoryItem(id: "investment", name: String(localized: "理财收益"), icon: "chart.line.uptrend.xyaxis", color: Color(red: 0.08, green: 0.68, blue: 0.55), defaultAccountPrefix: "Income:Investment"),
        CookieCategoryItem(id: "bonus", name: String(localized: "奖金福利"), icon: "gift.fill", color: Color(red: 0.92, green: 0.28, blue: 0.28), defaultAccountPrefix: "Income:Bonus"),
        CookieCategoryItem(id: "reimbursement", name: String(localized: "报销返还"), icon: "arrow.uturn.left.circle.fill", color: Color(red: 0.16, green: 0.54, blue: 0.95), defaultAccountPrefix: "Income:Reimbursement"),
        CookieCategoryItem(id: "other_income", name: String(localized: "其它收入"), icon: "arrow.down.circle.fill", color: Color(red: 0.12, green: 0.68, blue: 0.36), defaultAccountPrefix: "Income:Other")
    ]
}

struct CookieKeypadCalculator {
    private(set) var expression: String = "0"

    var displayText: String {
        expression.isEmpty ? "0" : expression
    }

    var pendingOperation: String? {
        if let lastOpIndex = expression.lastIndex(where: { $0 == "+" || $0 == "-" }),
           lastOpIndex != expression.startIndex {
            return String(expression[lastOpIndex])
        }
        return nil
    }

    var evaluatedResult: Decimal? {
        evaluate(expression)
    }

    /// The unsigned amount the keypad stands for, as posting text. A pending
    /// expression is evaluated first: stripping its operators would turn
    /// `50-20` into `5020`. Plain input is kept as typed (`12.50`).
    var committedMagnitudeText: String {
        guard pendingOperation != nil else {
            return displayText.replacingOccurrences(of: "-", with: "")
        }
        guard let result = evaluatedResult else { return "0" }
        return ExactBookkeepingAmount.text(abs(result))
    }

    var isCalculationPending: Bool {
        guard pendingOperation != nil else { return false }
        let parts = expression.components(separatedBy: CharacterSet(charactersIn: "+-"))
        return parts.count >= 2 && !(parts.last?.isEmpty ?? true)
    }

    mutating func appendDigit(_ digit: String) {
        if expression == "0" && digit != "." {
            expression = digit
        } else {
            if digit == "." {
                let currentNumberPart = expression.components(separatedBy: CharacterSet(charactersIn: "+-")).last ?? ""
                if currentNumberPart.contains(".") { return }
                if currentNumberPart.isEmpty {
                    expression += "0."
                    return
                }
            } else {
                let currentNumberPart = expression.components(separatedBy: CharacterSet(charactersIn: "+-")).last ?? ""
                if let dotIndex = currentNumberPart.firstIndex(of: ".") {
                    let decimals = currentNumberPart[currentNumberPart.index(after: dotIndex)...]
                    if decimals.count >= 2 { return }
                }
            }
            expression += digit
        }
    }

    mutating func appendOperator(_ op: String) {
        guard !expression.isEmpty else { return }
        if let last = expression.last, last == "+" || last == "-" {
            expression.removeLast()
            expression.append(contentsOf: op)
            return
        }
        if isCalculationPending, let result = evaluatedResult {
            expression = formatDecimal(result) + op
        } else {
            expression += op
        }
    }

    mutating func deleteLast() {
        if expression.count <= 1 {
            expression = "0"
        } else {
            expression.removeLast()
            if expression.isEmpty {
                expression = "0"
            }
        }
    }

    mutating func clear() {
        expression = "0"
    }

    mutating func evaluateToResult() {
        if let result = evaluatedResult {
            expression = formatDecimal(result)
        }
    }

    private func evaluate(_ expr: String) -> Decimal? {
        var trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("+") || trimmed.hasSuffix("-") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }

        var tokens: [String] = []
        var currentToken = ""
        for (idx, char) in trimmed.enumerated() {
            if (char == "+" || char == "-") && idx > 0 {
                tokens.append(currentToken)
                tokens.append(String(char))
                currentToken = ""
            } else {
                currentToken.append(char)
            }
        }
        if !currentToken.isEmpty { tokens.append(currentToken) }

        guard !tokens.isEmpty, let firstDecimal = Decimal(string: tokens[0], locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        var total = firstDecimal
        var i = 1
        while i + 1 < tokens.count {
            let op = tokens[i]
            if let val = Decimal(string: tokens[i + 1], locale: Locale(identifier: "en_US_POSIX")) {
                if op == "+" { total += val }
                else if op == "-" { total -= val }
            }
            i += 2
        }
        return total
    }

    private func formatDecimal(_ dec: Decimal) -> String {
        let number = NSDecimalNumber(decimal: dec)
        let handler = NSDecimalNumberHandler(
            roundingMode: .plain,
            scale: 2,
            raiseOnExactness: false,
            raiseOnOverflow: false,
            raiseOnUnderflow: false,
            raiseOnDivideByZero: false
        )
        let rounded = number.rounding(accordingToBehavior: handler)
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        formatter.decimalSeparator = "."
        formatter.groupingSeparator = ""
        formatter.numberStyle = .decimal
        return formatter.string(from: rounded) ?? "\(rounded)"
    }
}

struct CookieKeypadView: View {
    @Binding var calculator: CookieKeypadCalculator
    let actionTitle: String
    let actionColor: Color
    let saving: Bool
    let onCommit: () -> Void

    var body: some View {
        // `.band`: the keypad is the screen's one sunken well. Keys are square
        // cells split by 1px `--rule` hairlines rather than separate tiles.
        VStack(spacing: 1) {
            HStack(spacing: 1) {
                keypadButton("7") { calculator.appendDigit("7") }
                keypadButton("8") { calculator.appendDigit("8") }
                keypadButton("9") { calculator.appendDigit("9") }
                keypadDeleteButton()
            }
            HStack(spacing: 1) {
                keypadButton("4") { calculator.appendDigit("4") }
                keypadButton("5") { calculator.appendDigit("5") }
                keypadButton("6") { calculator.appendDigit("6") }
                keypadOperatorButton("+") { calculator.appendOperator("+") }
            }
            HStack(spacing: 1) {
                keypadButton("1") { calculator.appendDigit("1") }
                keypadButton("2") { calculator.appendDigit("2") }
                keypadButton("3") { calculator.appendDigit("3") }
                keypadOperatorButton("-") { calculator.appendOperator("-") }
            }
            HStack(spacing: 1) {
                keypadButton(".") { calculator.appendDigit(".") }
                keypadButton("0") { calculator.appendDigit("0") }
                keypadButton("=") { calculator.evaluateToResult() }
                keypadActionButton()
            }
        }
        .padding(.top, 1)
        .background(BalancedPalette.rule)
        .background(BalancedPalette.sunken.ignoresSafeArea(edges: .bottom))
    }

    // Each key gives exactly one haptic: the selection tick in its action, which
    // fires only for a completed tap. The press style's own haptic is off here,
    // and so is not tied to Reduce Motion either.
    private func keypadButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            Text(label)
                .balancedFont(size: 22, weight: .text)
                .monospacedDigit()
                .foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(BalancedPalette.sunken)
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityIdentifier("keypad-\(label)")
    }

    private func keypadOperatorButton(_ op: String, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            // U+2212 for the displayed minus (display only — the expression
            // the calculator parses stays ASCII `-`).
            Text(op == "-" ? "−" : op)
                .balancedFont(size: 22, weight: .text)
                .foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(BalancedPalette.sunken)
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityIdentifier("keypad-op-\(op)")
    }

    private func keypadDeleteButton() -> some View {
        Button {
            LedgerFeedback.selection()
            calculator.deleteLast()
        } label: {
            Image(systemName: "delete.backward")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(BalancedPalette.sunken)
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                LedgerFeedback.medium()
                calculator.clear()
            }
        )
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        // The glyph alone gives VoiceOver nothing useful, and long-press-to-clear
        // needs an action it can reach.
        .accessibilityLabel(String(localized: "删除"))
        .accessibilityAction(named: Text("清空")) { calculator.clear() }
        .accessibilityIdentifier("keypad-delete")
    }

    private func keypadActionButton() -> some View {
        Button(action: onCommit) {
            ZStack {
                if saving {
                    ProgressView()
                        .tint(BalancedPalette.page)
                } else {
                    Text(actionTitle)
                        .balancedFont(size: 17, weight: .medium)
                        .foregroundStyle(BalancedPalette.page)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(BalancedPalette.ink)

        }
        .disabled(saving)
        .accessibilityLabel(saving ? String(localized: "正在保存") : actionTitle)
        // `onCommit` gives this key its one haptic: a tick for "=", a tap for save.
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityIdentifier("fast-entry-save-button")
    }
}

struct CookieFastTransactionEditorBody: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var preparedBookkeeping: PreparedBookkeepingChange?
    /// The entry behind `preparedBookkeeping`, for the saved notice.
    @State private var preparedEntry: LedgerTransactionEntry?
    @Environment(\.dismiss) private var dismiss

    let transaction: LedgerTransaction?
    let accounts: [LedgerAccount]
    let commodities: [String]
    let initialDate: Date
    let initialPayee: String
    let initialNarration: String
    let initialTags: String
    let initialPostings: [EditableTransactionPosting]
    let onSave: (LedgerTransactionEntry) async throws -> Void
    let onSwitchToAdvanced: (Date, String, String, [EditableTransactionPosting]) -> Void

    @State private var kind: CookieEntryKind = .expense
    @State private var calculator = CookieKeypadCalculator()
    @State private var selectedCategoryID: String = "food"
    @State private var customExpenseAccount: String?
    @State private var customIncomeAccount: String?

    @State private var assetAccount: String = ""
    @State private var transferSourceAccount: String = ""
    @State private var transferTargetAccount: String = ""
    // onAppear re-fires after the account picker / preview covers dismiss;
    // setup must run once or it clobbers the user's selections.
    @State private var didSetup = false

    @State private var date: Date = Date()
    @State private var payee: String = ""
    @State private var narration: String = ""
    // The narration save() filled in from the category when no payee was
    // given. Left untouched, it follows a category change on edit.
    @State private var autoNarration: String?
    @State private var tagsText: String = ""
    @State private var selectedCurrency: String = "CNY"

    private enum FocusedField: Hashable {
        case payee
        case narration
    }
    @FocusState private var focusedField: FocusedField?

    // Multi-posting / Split mode
    @State private var isSplitMode: Bool = false
    @State private var splitPostings: [EditableTransactionPosting] = []
    @State private var activePostingIndex: Int = 0

    @State private var saving = false
    @State private var errorMessage: String?
    @State private var activeAccountPickerPurpose: AccountPickerPurpose?
    @State private var showDatePickerSheet = false
    @State private var failureFeedback = 0

    private var currentCategoryDisplayName: String {
        if kind == .expense {
            if let custom = customExpenseAccount, !custom.isEmpty {
                return accounts.first(where: { $0.account == custom })?.displayLabel ?? custom.components(separatedBy: ":").last ?? custom
            }
            if let item = CookieCategoryItem.expenseCategories.first(where: { $0.id == selectedCategoryID }) {
                return item.name
            }
            return String(localized: "支出分类")
        } else if kind == .income {
            if let custom = customIncomeAccount, !custom.isEmpty {
                return accounts.first(where: { $0.account == custom })?.displayLabel ?? custom.components(separatedBy: ":").last ?? custom
            }
            if let item = CookieCategoryItem.incomeCategories.first(where: { $0.id == selectedCategoryID }) {
                return item.name
            }
            return String(localized: "收入分类")
        }
        return String(localized: "分类")
    }

    private enum AccountPickerPurpose: Identifiable, Equatable {
        case funding
        case transferSource
        case transferTarget
        case customCategory
        case splitPosting(Int)

        var id: String {
            switch self {
            case .funding: return "funding"
            case .transferSource: return "transferSource"
            case .transferTarget: return "transferTarget"
            case .customCategory: return "customCategory"
            case .splitPosting(let idx): return "splitPosting_\(idx)"
            }
        }
    }

    private var availableCurrencies: [String] {
        var list = ["CNY", "USD", "EUR", "HKD", "JPY", "GBP"]
        for c in commodities where !list.contains(c) && !c.isEmpty {
            list.append(c)
        }
        if !list.contains(selectedCurrency) && !selectedCurrency.isEmpty {
            list.append(selectedCurrency)
        }
        return list
    }

    static func currencySymbol(for code: String) -> String {
        switch code {
        case "CNY", "RMB": return "¥"
        case "USD": return "$"
        case "EUR": return "€"
        case "GBP": return "£"
        case "HKD": return "HK$"
        case "JPY": return "¥"
        default: return code
        }
    }

    private var activePostings: [EditableTransactionPosting] {
        if isSplitMode {
            return splitPostings
        }
        let amt = calculator.committedMagnitudeText
        let amtStr = (amt.isEmpty || amt == "0") ? "0.00" : amt
        let negAmtStr = "-\(amtStr)"
        let simple: [EditableTransactionPosting]
        switch kind {
        case .expense:
            simple = [
                EditableTransactionPosting(account: resolveExpenseAccount(), amount: amtStr, currency: selectedCurrency),
                EditableTransactionPosting(account: assetAccount, amount: negAmtStr, currency: selectedCurrency)
            ]
        case .income:
            simple = [
                EditableTransactionPosting(account: resolveIncomeAccount(), amount: negAmtStr, currency: selectedCurrency),
                EditableTransactionPosting(account: assetAccount, amount: amtStr, currency: selectedCurrency)
            ]
        case .transfer:
            simple = [
                EditableTransactionPosting(account: transferTargetAccount, amount: amtStr, currency: selectedCurrency),
                EditableTransactionPosting(account: transferSourceAccount, amount: negAmtStr, currency: selectedCurrency)
            ]
        }
        // The advanced form saves these as they are, so carry the original
        // posting flags over rather than dropping them on the way.
        let original = transaction?.editableEntry?.postings ?? []
        let matches = TransactionEditorView.matchedPostingIndices(
            newAccounts: simple.map(\.account), originalAccounts: original.map(\.account))
        return zip(simple, matches).map { posting, match -> EditableTransactionPosting in
            guard let match, let flag = original[match].flag else { return posting }
            return EditableTransactionPosting(
                id: posting.id, account: posting.account, amount: posting.amount,
                currency: posting.currency, flag: flag)
        }
    }

    private var currentCategories: [CookieCategoryItem] {
        kind == .income ? CookieCategoryItem.incomeCategories : CookieCategoryItem.expenseCategories
    }

    private var activeAccounts: [LedgerAccount] {
        accounts.filter(\.active)
    }

    private var assetAccounts: [LedgerAccount] {
        let matching = activeAccounts.filter {
            $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:CN:CreditCard") || $0.account.hasPrefix("Liabilities:CreditCard")
        }
        return matching.isEmpty ? activeAccounts : matching
    }

    private var expenseAccounts: [LedgerAccount] {
        activeAccounts.filter { $0.account.hasPrefix("Expenses:") }
    }

    private var incomeAccounts: [LedgerAccount] {
        activeAccounts.filter { $0.account.hasPrefix("Income:") }
    }

    private var splitBalanceSum: Decimal {
        splitPostings.reduce(Decimal.zero) { sum, p in
            sum + (Decimal(string: p.amount) ?? Decimal.zero)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }
                        .padding(.horizontal, LedgerSpacing.md)
                        .padding(.top, LedgerSpacing.xs)
                }

                typeSwitcher
                    .padding(.horizontal, LedgerSpacing.lg)
                    .padding(.top, LedgerSpacing.xs)

                heroAmountDisplay
                    .padding(.horizontal, LedgerSpacing.lg)
                    .padding(.top, 18)

                if isSplitMode {
                    splitPostingsView
                        .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            if kind != .transfer {
                                categoryGrid
                            }
                            entryFields
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .frame(maxHeight: .infinity)
                }

                entryFooter
                    .padding(.horizontal, LedgerSpacing.lg)

                if focusedField == nil {
                    CookieKeypadView(
                        calculator: $calculator,
                        actionTitle: calculator.isCalculationPending ? "=" : (transaction == nil ? String(localized: "保存") : String(localized: "完成")),
                        actionColor: kind.themeColor,
                        saving: saving,
                        onCommit: {
                            if calculator.isCalculationPending {
                                calculator.evaluateToResult()
                                updateActivePostingAmount()
                                LedgerFeedback.selection()
                            } else {
                                LedgerFeedback.light()
                                Task { await save() }
                            }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .ledgerAnimation(LedgerMotion.disclose, value: focusedField != nil)
            .background(BalancedPalette.page)
            .contentShape(Rectangle())
            .onTapGesture {
                if focusedField != nil {
                    focusedField = nil
                }
            }
            .navigationTitle(transaction == nil ? "记一笔" : "编辑交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("高级") {
                        LedgerFeedback.light()
                        onSwitchToAdvanced(date, payee, narration, activePostings)
                    }
                    .font(.system(size: 15, weight: .medium))
                    .disabled(saving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .payee {
                        Button("切换到备注") {
                            focusedField = .narration
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BalancedPalette.ink)
                    } else if focusedField == .narration {
                        Button("切换到商户") {
                            focusedField = .payee
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BalancedPalette.ink)
                    }
                    Spacer()
                    Button("收起键盘") {
                        focusedField = nil
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(BalancedPalette.ink)
                }
            }
            .sheet(item: $activeAccountPickerPurpose) { purpose in
                accountPickerSheet(for: purpose)
            }
            .sheet(isPresented: $showDatePickerSheet) {
                datePickerSheet
            }
            .sensoryFeedback(.error, trigger: failureFeedback)
            .fullScreenCover(item: $preparedBookkeeping) { preview in
                BookkeepingPreviewView(preview: preview, islandNotice: .entries(preparedEntry.map { [$0] } ?? [])) { _ in dismiss() }
            }
            .onAppear {
                guard !didSetup else { return }
                didSetup = true
                setupFromInitialValues()
            }
            .onChange(of: calculator.displayText) { _, _ in
                if isSplitMode {
                    updateActivePostingAmount()
                }
            }
        }
    }

    private var typeSwitcher: some View {
        Group {
            if isSplitMode {
                HStack(spacing: 8) {
                    Text("多分录拆分模式")
                        .balancedFont(size: 14, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)

                    Spacer()

                    Button {
                        LedgerFeedback.light()
                        withLedgerAnimation(LedgerMotion.toggle) {
                            isSplitMode = false
                        }
                    } label: {
                        Text("返回单分类")
                            .balancedFont(size: 12.5)
                            .foregroundStyle(BalancedPalette.ink)
                            .padding(.bottom, 1)
                            .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            } else {
                HStack(spacing: 0) {
                    ForEach(CookieEntryKind.allCases) { entryKind in
                        Button {
                            LedgerFeedback.selection()
                            withLedgerAnimation(LedgerMotion.toggle) {
                                kind = entryKind
                                if entryKind == .income && !CookieCategoryItem.incomeCategories.contains(where: { $0.id == selectedCategoryID }) {
                                    selectedCategoryID = CookieCategoryItem.incomeCategories.first?.id ?? "salary"
                                } else if entryKind == .expense && !CookieCategoryItem.expenseCategories.contains(where: { $0.id == selectedCategoryID }) {
                                    selectedCategoryID = CookieCategoryItem.expenseCategories.first?.id ?? "food"
                                }
                            }
                        } label: {
                            BalancedMark(title: entryKind.title, selected: kind == entryKind)
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
            }
        }
    }

    /// Direction is the one thing chroma means in Balanced, so the draft amount
    /// takes `--out` / `--in`; a transfer or a split has no single direction.
    private var amountColor: Color {
        guard !isSplitMode else { return BalancedPalette.ink }
        switch kind {
        case .expense: return BalancedPalette.expense
        case .income: return BalancedPalette.income
        case .transfer: return BalancedPalette.ink
        }
    }

    private var heroAmountDisplay: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center) {
                Text(isSplitMode && splitPostings.indices.contains(activePostingIndex)
                     ? "分录 \(activePostingIndex + 1) / \(splitPostings.count)" : "金额")
                    .balancedFont(size: 12.5, weight: .medium)
                    .tracking(0.375)
                    .foregroundStyle(BalancedPalette.meta)
                Spacer()
                currencyMenu
            }

            HStack(alignment: .lastTextBaseline, spacing: 4) {
                // `.key--total`: the currency symbol at 0.62em in `--ink-3`, so
                // the figure reads as a number first and a currency second.
                Text(currencySymbol)
                    .balancedFont(size: 25, weight: .text, relativeTo: .title)
                    .foregroundStyle(BalancedPalette.meta)
                // U+2212 for the displayed minus; the calculator's own expression
                // stays ASCII so parsing is unaffected.
                // Digits roll as they are typed, and "=" rolls the expression
                // into its result, like every other amount in the app.
                Text(calculator.displayText.replacingOccurrences(of: "-", with: "−"))
                    .balancedFont(size: 40, weight: .medium, relativeTo: .largeTitle)
                    .monospacedDigit()
                    .tracking(-0.4)
                    .foregroundStyle(amountColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Spacer(minLength: 8)
                if !isSplitMode, calculator.isCalculationPending, let res = calculator.evaluatedResult {
                    Text(verbatim: "= \(res)")
                        .balancedFont(size: 15)
                        .monospacedDigit()
                        .foregroundStyle(BalancedPalette.meta)
                        .contentTransition(.numericText())
                        .transition(.opacity.combined(with: .offset(x: 6)))
                }
            }
            .ledgerAnimation(LedgerMotion.entry, value: calculator.displayText)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("金额 \(calculator.displayText) \(selectedCurrency)")
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
    }

    private var currencyMenu: some View {
        Menu {
            ForEach(availableCurrencies, id: \.self) { curr in
                Button {
                    selectedCurrency = curr
                    LedgerFeedback.selection()
                } label: {
                    if curr == selectedCurrency {
                        Label("\(curr) (\(Self.currencySymbol(for: curr)))", systemImage: "checkmark")
                    } else {
                        Text("\(curr) (\(Self.currencySymbol(for: curr)))")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selectedCurrency)
                    .balancedFont(size: 12.5)
                    .foregroundStyle(BalancedPalette.secondary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(BalancedPalette.edge)
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .padding(.vertical, -10)
        .accessibilityLabel("选择货币，当前\(selectedCurrency)")
    }

    /// Split postings as plain ledger rows: label over mono path, the amount
    /// flush right. The active posting — the one the keypad edits — carries
    /// the `.mark` underline on its amount and a 2px ink bar at the edge.
    private var splitPostingsView: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("分录")
                        .balancedFont(size: 12.5, weight: .medium)
                        .tracking(0.375)
                        .foregroundStyle(BalancedPalette.meta)
                    Spacer()
                    let sum = splitBalanceSum
                    if abs(sum) < 0.001 {
                        BalancedTag(text: String(localized: "已配平"), kind: .ok)
                    } else {
                        Text("差额 \(formattedDecimal(-sum))")
                            .balancedFont(size: 12.5)
                            .monospacedDigit()
                            .foregroundStyle(BalancedPalette.expense)
                        Button {
                            autoBalanceSplit()
                        } label: {
                            linkLabel(String(localized: "配平"), color: BalancedPalette.ink)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(minHeight: 44)
                .padding(.horizontal, LedgerSpacing.lg)

                ForEach(Array(splitPostings.enumerated()), id: \.offset) { index, posting in
                    let isSelected = index == activePostingIndex
                    let amount = posting.amount.isEmpty ? "0.00" : posting.amount

                    HStack(spacing: 12) {
                        Button {
                            LedgerFeedback.light()
                            activeAccountPickerPurpose = .splitPosting(index)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(posting.account.isEmpty ? String(localized: "选择账户") : accountDisplayName(posting.account))
                                    .balancedFont(size: 15, weight: .text)
                                    .foregroundStyle(posting.account.isEmpty ? BalancedPalette.expense : BalancedPalette.ink)
                                    .lineLimit(1)
                                if !posting.account.isEmpty {
                                    Text(posting.account)
                                        .balancedMono(size: 11.5)
                                        .foregroundStyle(BalancedPalette.meta)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            selectPosting(index: index)
                        } label: {
                            Text(amount.replacingOccurrences(of: "-", with: "−"))
                                .balancedFont(size: 15, weight: isSelected ? .medium : .text)
                                .monospacedDigit()
                                .foregroundStyle(BalancedPalette.ink)
                                .padding(.bottom, 5)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(isSelected ? BalancedPalette.ink : Color.clear).frame(height: 2)
                                }
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])

                        if splitPostings.count > 2 {
                            Button {
                                removePosting(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(BalancedPalette.meta)
                                    .frame(width: 32, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除第 \(index + 1) 条分录")
                        }
                    }
                    .frame(minHeight: 56)
                    .padding(.horizontal, LedgerSpacing.lg)
                    .overlay(alignment: .leading) {
                        if isSelected { BalancedPalette.ink.frame(width: 2) }
                    }
                    .overlay(alignment: .bottom) {
                        BalancedPalette.rule.frame(height: 1).padding(.leading, LedgerSpacing.lg)
                    }
                }

                Button {
                    addSplitPosting()
                } label: {
                    linkLabel(String(localized: "添加分录"), color: BalancedPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, LedgerSpacing.lg)
            }
        }
    }

    private func updateActivePostingAmount() {
        guard isSplitMode, splitPostings.indices.contains(activePostingIndex) else { return }
        // Runs on every keystroke, so a pending `100-30` is stored as 70: the
        // balance, 配平 and a switch to another posting all read this value.
        let clean = calculator.committedMagnitudeText
        let isNegative = splitPostings[activePostingIndex].amount.hasPrefix("-")
        splitPostings[activePostingIndex].amount = (isNegative ? "-" : "") + clean
    }

    private func selectPosting(index: Int) {
        guard splitPostings.indices.contains(index) else { return }
        activePostingIndex = index
        let rawAmt = splitPostings[index].amount.replacingOccurrences(of: "-", with: "")
        var newCalc = CookieKeypadCalculator()
        for ch in rawAmt {
            newCalc.appendDigit(String(ch))
        }
        calculator = newCalc
        LedgerFeedback.selection()
    }

    private func toggleSplitMode() {
        if !isSplitMode {
            calculator.evaluateToResult()
            let amt = calculator.evaluatedResult ?? Decimal.zero
            let amtStr = String(format: "%.2f", NSDecimalNumber(decimal: amt).doubleValue)
            let negAmtStr = String(format: "-%.2f", NSDecimalNumber(decimal: amt).doubleValue)

            if splitPostings.isEmpty || splitPostingsMatchSimpleDraft {
                switch kind {
                case .expense:
                    splitPostings = [
                        EditableTransactionPosting(account: resolveExpenseAccount(), amount: amtStr, currency: selectedCurrency),
                        EditableTransactionPosting(account: assetAccount, amount: negAmtStr, currency: selectedCurrency)
                    ]
                case .income:
                    splitPostings = [
                        EditableTransactionPosting(account: resolveIncomeAccount(), amount: negAmtStr, currency: selectedCurrency),
                        EditableTransactionPosting(account: assetAccount, amount: amtStr, currency: selectedCurrency)
                    ]
                case .transfer:
                    splitPostings = [
                        EditableTransactionPosting(account: transferTargetAccount, amount: amtStr, currency: selectedCurrency),
                        EditableTransactionPosting(account: transferSourceAccount, amount: negAmtStr, currency: selectedCurrency)
                    ]
                }
            }
            isSplitMode = true
            selectPosting(index: 0)
        } else {
            isSplitMode = false
        }
    }

    private func addSplitPosting() {
        let diff = -splitBalanceSum
        let diffStr = String(format: "%.2f", NSDecimalNumber(decimal: diff).doubleValue)
        let newPosting = EditableTransactionPosting(
            account: "",
            amount: diffStr,
            currency: selectedCurrency
        )
        splitPostings.append(newPosting)
        selectPosting(index: splitPostings.count - 1)
        LedgerFeedback.selection()
    }

    private func removePosting(at index: Int) {
        guard splitPostings.count > 2 else { return }
        splitPostings.remove(at: index)
        if activePostingIndex >= splitPostings.count {
            activePostingIndex = splitPostings.count - 1
        }
        selectPosting(index: activePostingIndex)
        LedgerFeedback.light()
    }

    private func autoBalanceSplit() {
        let sum = splitBalanceSum
        guard abs(sum) >= 0.001 else { return }
        let diff = -sum
        if splitPostings.indices.contains(activePostingIndex) {
            let current = Decimal(string: splitPostings[activePostingIndex].amount) ?? Decimal.zero
            let balanced = current + diff
            splitPostings[activePostingIndex].amount = String(format: "%.2f", NSDecimalNumber(decimal: balanced).doubleValue)
            selectPosting(index: activePostingIndex)
        } else {
            addSplitPosting()
        }
        LedgerFeedback.success()
    }

    private func formattedDecimal(_ val: Decimal) -> String {
        String(format: "%.2f", NSDecimalNumber(decimal: val).doubleValue)
    }

    /// Categories as words, not icons: four columns of labels, the active one
    /// carrying the `.mark` underline. A custom account picked through 更多
    /// takes the last cell, so the choice stays visible in the grid.
    private var categoryGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 4)
        let customName = customCategoryDisplayName

        return LazyVGrid(columns: columns, spacing: 0) {
            ForEach(currentCategories) { cat in
                let isSelected = customName == nil && selectedCategoryID == cat.id
                Button {
                    LedgerFeedback.selection()
                    focusedField = nil
                    selectedCategoryID = cat.id
                    customExpenseAccount = nil
                    customIncomeAccount = nil
                } label: {
                    BalancedMark(title: cat.name, selected: isSelected, size: 14)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            Button {
                LedgerFeedback.light()
                focusedField = nil
                activeAccountPickerPurpose = .customCategory
            } label: {
                BalancedMark(title: customName ?? String(localized: "更多…"), selected: customName != nil, size: 14)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择分类，当前\(currentCategoryDisplayName)")
            .accessibilityIdentifier("CookieFastCategoryButton")
        }
        .padding(.horizontal, LedgerSpacing.md)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
    }

    private var customCategoryDisplayName: String? {
        if kind == .expense, let custom = customExpenseAccount {
            return accounts.first(where: { $0.account == custom })?.displayLabel ?? custom.components(separatedBy: ":").last
        }
        if kind == .income, let custom = customIncomeAccount {
            return accounts.first(where: { $0.account == custom })?.displayLabel ?? custom.components(separatedBy: ":").last
        }
        return nil
    }

    /// `.field-row`: the label in `--ink-2` on the left, the value flush right,
    /// a 1px `--rule` under each row. The same rows the Balanced 记一笔 frame uses.
    private func fieldRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 16) {
            Text(label)
                .balancedFont(size: 14)
                .foregroundStyle(BalancedPalette.secondary)
                .fixedSize()
            Spacer(minLength: 8)
            value()
        }
        .frame(minHeight: 44)
        .padding(.horizontal, LedgerSpacing.lg)
        .overlay(alignment: .bottom) {
            BalancedPalette.rule.frame(height: 1).padding(.leading, LedgerSpacing.lg)
        }
    }

    private func pickerRow(_ label: String, value: String, identifier: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.light()
            focusedField = nil
            action()
        } label: {
            fieldRow(label) {
                HStack(spacing: 8) {
                    Text(value)
                        .balancedFont(size: 15, weight: .text)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(BalancedPalette.edge)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accessibility)，当前\(value)")
        .accessibilityIdentifier(identifier)
    }

    private func textRow(_ label: String, text: Binding<String>, field: FocusedField, identifier: String) -> some View {
        fieldRow(label) {
            TextField("选填", text: text)
                .balancedFont(size: 15, weight: .text)
                .foregroundStyle(BalancedPalette.ink)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: field)
                .submitLabel(field == .payee ? .next : .done)
                .onSubmit { focusedField = field == .payee ? .narration : nil }
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
        .contentShape(Rectangle())
        .onTapGesture { focusedField = field }
    }

    private var entryFields: some View {
        VStack(spacing: 0) {
            if kind == .transfer {
                pickerRow(String(localized: "转出"), value: accountDisplayName(transferSourceAccount),
                          identifier: "CookieFastTransferSourceButton", accessibility: String(localized: "选择转出账户")) {
                    activeAccountPickerPurpose = .transferSource
                }
                pickerRow(String(localized: "转入"), value: accountDisplayName(transferTargetAccount),
                          identifier: "CookieFastTransferTargetButton", accessibility: String(localized: "选择转入账户")) {
                    activeAccountPickerPurpose = .transferTarget
                }
            } else {
                pickerRow(kind == .expense ? String(localized: "付款账户") : String(localized: "收款账户"), value: accountDisplayName(assetAccount),
                          identifier: "CookieFastAccountButton",
                          accessibility: kind == .expense ? String(localized: "选择付款账户") : String(localized: "选择收款账户")) {
                    activeAccountPickerPurpose = .funding
                }
            }
            pickerRow(String(localized: "日期"), value: dateChipLabel, identifier: "CookieFastDateButton", accessibility: String(localized: "选择日期")) {
                showDatePickerSheet = true
            }
            textRow(kind == .income ? String(localized: "付款方") : String(localized: "商户"), text: $payee, field: .payee, identifier: "CookieFastPayeeField")
            textRow(String(localized: "备注"), text: $narration, field: .narration, identifier: "CookieFastNarrationField")
        }
    }

    /// `.link`: 12.5px text over a 1px `--rule-strong` underline.
    private func linkLabel(_ title: String, color: Color = BalancedPalette.secondary) -> some View {
        Text(title)
            .balancedFont(size: 12.5)
            .foregroundStyle(color)
            .padding(.bottom, 1)
            .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
    }

    private var entryFooter: some View {
        HStack(spacing: 20) {
            Spacer(minLength: 0)
            if !isSplitMode {
                Button {
                    LedgerFeedback.selection()
                    focusedField = nil
                    withLedgerAnimation(LedgerMotion.disclose) { toggleSplitMode() }
                } label: {
                    linkLabel(String(localized: "拆分成多条分录"))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("开启分录拆分")
                .accessibilityIdentifier("CookieFastSplitButton")
            }
        }
    }

    private func accountPickerSheet(for purpose: AccountPickerPurpose) -> some View {
        let choices: [LedgerAccountChoice] = {
            switch purpose {
            case .funding, .transferSource, .transferTarget:
                return assetAccounts.map {
                    LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                }
            case .customCategory:
                if kind == .expense {
                    if !expenseAccounts.isEmpty {
                        return expenseAccounts.map {
                            LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                        }
                    }
                    return CookieCategoryItem.expenseCategories.map {
                        LedgerAccountChoice(account: $0.defaultAccountPrefix, label: $0.name, group: "Expenses", active: true)
                    }
                } else {
                    if !incomeAccounts.isEmpty {
                        return incomeAccounts.map {
                            LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                        }
                    }
                    return CookieCategoryItem.incomeCategories.map {
                        LedgerAccountChoice(account: $0.defaultAccountPrefix, label: $0.name, group: "Income", active: true)
                    }
                }
            case .splitPosting:
                return activeAccounts.map {
                    LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                }
            }
        }()

        let title: String = {
            switch purpose {
            case .funding: return kind == .expense ? String(localized: "选择付款账户") : String(localized: "选择收款账户")
            case .transferSource: return String(localized: "选择转出账户")
            case .transferTarget: return String(localized: "选择转入账户")
            case .customCategory: return kind == .expense ? String(localized: "选择支出分类") : String(localized: "选择收入分类")
            case .splitPosting(let idx): return String(localized: "选择第 \(idx + 1) 条分录账户")
            }
        }()

        return NavigationStack {
            LedgerAccountPicker(
                title: title,
                accounts: choices,
                selection: Binding(
                    get: {
                        switch purpose {
                        case .funding: return assetAccount
                        case .transferSource: return transferSourceAccount.isEmpty ? assetAccount : transferSourceAccount
                        case .transferTarget: return transferTargetAccount
                        case .customCategory:
                            return (kind == .expense ? customExpenseAccount : customIncomeAccount) ?? ""
                        case .splitPosting(let idx):
                            return splitPostings.indices.contains(idx) ? splitPostings[idx].account : ""
                        }
                    },
                    set: { newAcc in
                        switch purpose {
                        case .funding: assetAccount = newAcc
                        case .transferSource: transferSourceAccount = newAcc
                        case .transferTarget: transferTargetAccount = newAcc
                        case .customCategory:
                            if kind == .expense {
                                customExpenseAccount = newAcc
                                if let matchedCat = CookieCategoryItem.expenseCategories.first(where: { newAcc.hasPrefix($0.defaultAccountPrefix) }) {
                                    selectedCategoryID = matchedCat.id
                                } else {
                                    selectedCategoryID = ""
                                }
                            } else {
                                customIncomeAccount = newAcc
                                if let matchedCat = CookieCategoryItem.incomeCategories.first(where: { newAcc.hasPrefix($0.defaultAccountPrefix) }) {
                                    selectedCategoryID = matchedCat.id
                                } else {
                                    selectedCategoryID = ""
                                }
                            }
                        case .splitPosting(let idx):
                            if splitPostings.indices.contains(idx) {
                                splitPostings[idx].account = newAcc
                            }
                        }
                        activeAccountPickerPurpose = nil
                    }
                )
            )
        }
    }

    /// 记账日期 — `.seg`-style quick-date strip over the page, no panel card.
    private var datePickerSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    quickDateButton(title: String(localized: "今天"), targetDate: Date())
                    quickDateButton(title: String(localized: "昨天"), targetDate: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
                    quickDateButton(title: String(localized: "前天"), targetDate: Calendar.current.date(byAdding: .day, value: -2, to: Date()) ?? Date())
                }
                .padding(.top, 16)

                DatePicker("选择日期", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(BalancedPalette.ink)
                    .padding(.horizontal)

                Spacer()
            }
            .background(BalancedPalette.page)
            .navigationTitle("记账日期")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showDatePickerSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// `.seg-inline`: 1px `--edge` border, `--ink` fill only on the active item.
    private func quickDateButton(title: String, targetDate: Date) -> some View {
        let isSameDay = Calendar.current.isDate(date, inSameDayAs: targetDate)
        return Button {
            LedgerFeedback.selection()
            date = targetDate
            showDatePickerSheet = false
        } label: {
            Text(title)
                .balancedFont(size: 13, weight: isSameDay ? .medium : .regular)
                .foregroundStyle(isSameDay ? BalancedPalette.page : BalancedPalette.secondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(isSameDay ? BalancedPalette.ink : BalancedPalette.sunken, in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var currencySymbol: String {
        Self.currencySymbol(for: selectedCurrency)
    }

    private var dateChipLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "今天") }
        if cal.isDateInYesterday(date) { return String(localized: "昨天") }
        return LedgerDateLabel.monthDay(date)
    }

    private func accountDisplayName(_ path: String) -> String {
        guard !path.isEmpty else { return String(localized: "选择账户") }
        return accounts.first(where: { $0.account == path })?.displayLabel ?? path.components(separatedBy: ":").last ?? path
    }

    private func setupFromInitialValues() {
        date = initialDate
        if CookieCategoryItem.expenseCategories.contains(where: { $0.name == initialPayee })
            || CookieCategoryItem.incomeCategories.contains(where: { $0.name == initialPayee })
            || initialPayee == String(localized: "记账") || initialPayee == String(localized: "拆分账单") || initialPayee == String(localized: "转账") {
            payee = ""
            if initialNarration.isEmpty {
                narration = initialPayee
            } else {
                narration = initialNarration
            }
        } else {
            payee = initialPayee
            narration = initialNarration
        }
        let generatedNarrations = (CookieCategoryItem.expenseCategories + CookieCategoryItem.incomeCategories).map(\.name)
            + [String(localized: "记账"), String(localized: "拆分账单"), String(localized: "转账"), String(localized: "支出"), String(localized: "收入")]
        if payee.isEmpty, generatedNarrations.contains(narration) {
            autoNarration = narration
        }
        tagsText = initialTags

        if initialPostings.count > 2 {
            isSplitMode = true
            splitPostings = initialPostings
            if let first = initialPostings.first, !first.currency.isEmpty {
                selectedCurrency = first.currency
            }
            selectPosting(index: 0)
        } else if initialPostings.count == 2 {
            let p1 = initialPostings[0]
            let p2 = initialPostings[1]

            selectedCurrency = p1.currency.isEmpty ? (p2.currency.isEmpty ? "CNY" : p2.currency) : p1.currency

            let rawAmt = (p1.amount.isEmpty || p1.amount == "0" || p1.amount == "0.00") ? p2.amount : p1.amount
            let amtStr = rawAmt.replacingOccurrences(of: "-", with: "")
            if !amtStr.isEmpty && amtStr != "0" && amtStr != "0.00" {
                var calc = CookieKeypadCalculator()
                for ch in amtStr { calc.appendDigit(String(ch)) }
                calculator = calc
            }

            let isP1Expense = p1.account.hasPrefix("Expenses:")
            let isP2Expense = p2.account.hasPrefix("Expenses:")
            let isP1Income = p1.account.hasPrefix("Income:")
            let isP2Income = p2.account.hasPrefix("Income:")

            if isP1Expense || isP2Expense {
                kind = .expense
                let expensePosting = isP1Expense ? p1 : p2
                let fundingPosting = isP1Expense ? p2 : p1
                let acc = expensePosting.account

                if let matchedCat = CookieCategoryItem.expenseCategories.first(where: { acc.hasPrefix($0.defaultAccountPrefix) || acc == $0.defaultAccountPrefix }) {
                    selectedCategoryID = matchedCat.id
                    if resolveExpenseAccount() == acc {
                        customExpenseAccount = nil
                    } else {
                        customExpenseAccount = acc
                    }
                } else {
                    selectedCategoryID = ""
                    customExpenseAccount = acc
                }
                assetAccount = fundingPosting.account
            } else if isP1Income || isP2Income {
                kind = .income
                let incomePosting = isP1Income ? p1 : p2
                let fundingPosting = isP1Income ? p2 : p1
                let acc = incomePosting.account

                if let matchedCat = CookieCategoryItem.incomeCategories.first(where: { acc.hasPrefix($0.defaultAccountPrefix) || acc == $0.defaultAccountPrefix }) {
                    selectedCategoryID = matchedCat.id
                    if resolveIncomeAccount() == acc {
                        customIncomeAccount = nil
                    } else {
                        customIncomeAccount = acc
                    }
                } else {
                    selectedCategoryID = ""
                    customIncomeAccount = acc
                }
                assetAccount = fundingPosting.account
            } else {
                kind = .transfer
                // The negative posting is the source regardless of posting order.
                // An elided (blank) amount balances the other posting, so it is
                // the source when the other one is positive.
                let a1 = p1.amount.trimmingCharacters(in: .whitespaces)
                let a2 = p2.amount.trimmingCharacters(in: .whitespaces)
                let p1IsSource = a1.hasPrefix("-") || (a1.isEmpty && !a2.hasPrefix("-"))
                transferSourceAccount = p1IsSource ? p1.account : p2.account
                transferTargetAccount = p1IsSource ? p2.account : p1.account
            }
        }
        if initialPostings.isEmpty {
            selectedCurrency = TransactionEditorView.defaultCurrency(
                valuation: session.ledger?.valuationCurrency, commodities: commodities)
        }

        if transferSourceAccount.isEmpty && transferTargetAccount.isEmpty {
            let remembered = CookieTransferMemory.load(validAccounts: Set(assetAccounts.map(\.account)))
            transferSourceAccount = remembered.source ?? ""
            transferTargetAccount = remembered.target ?? ""
        }

        if assetAccount.isEmpty, let remembered = CookieFundingMemory.load(validAccounts: Set(assetAccounts.map(\.account))) {
            assetAccount = remembered
        }
        if assetAccount.isEmpty {
            assetAccount = assetAccounts.first(where: { $0.account.contains("Wechat") || $0.account.contains("Alipay") || $0.account.contains("Bank") })?.account
                ?? assetAccounts.first?.account ?? "Assets:CN:Bank:Checking"
        }
        if transferSourceAccount.isEmpty {
            transferSourceAccount = assetAccount
        }
        if transferTargetAccount.isEmpty || transferTargetAccount == transferSourceAccount {
            transferTargetAccount = assetAccounts.first(where: { $0.account != transferSourceAccount })?.account
                ?? assetAccounts.last?.account ?? "Assets:CN:Wechat:Balance"
        }
    }

    /// Two-posting splits are just a copy of the simple draft; rebuild them
    /// from the currently selected accounts so they never go stale. Splits
    /// with extra postings are user work and are kept.
    private var splitPostingsMatchSimpleDraft: Bool {
        splitPostings.count <= 2
    }

    private func resolveExpenseAccount() -> String {
        if let custom = customExpenseAccount, !custom.isEmpty { return custom }
        guard let item = CookieCategoryItem.expenseCategories.first(where: { $0.id == selectedCategoryID }) else {
            return expenseAccounts.first?.account ?? "Expenses:Food:Meals"
        }
        if let exact = expenseAccounts.first(where: { $0.account == item.defaultAccountPrefix }) {
            return exact.account
        }
        if let matched = expenseAccounts.first(where: { $0.account.hasPrefix(item.defaultAccountPrefix) }) {
            return matched.account
        }
        if let byName = expenseAccounts.first(where: { $0.displayLabel == item.name }) {
            return byName.account
        }
        return expenseAccounts.first?.account ?? item.defaultAccountPrefix
    }

    private func resolveIncomeAccount() -> String {
        if let custom = customIncomeAccount, !custom.isEmpty { return custom }
        guard let item = CookieCategoryItem.incomeCategories.first(where: { $0.id == selectedCategoryID }) else {
            return incomeAccounts.first?.account ?? "Income:Salary"
        }
        if let exact = incomeAccounts.first(where: { $0.account == item.defaultAccountPrefix }) {
            return exact.account
        }
        if let matched = incomeAccounts.first(where: { $0.account.hasPrefix(item.defaultAccountPrefix) }) {
            return matched.account
        }
        if let byName = incomeAccounts.first(where: { $0.displayLabel == item.name }) {
            return byName.account
        }
        return incomeAccounts.first?.account ?? item.defaultAccountPrefix
    }

    private func save() async {
        guard !saving else { return }
        calculator.evaluateToResult()

        let cleanPayee = payee.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanNarration = narration.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanPayee.isEmpty, let autoNarration, cleanNarration == autoNarration {
            cleanNarration = ""
        }

        // If neither payee nor narration was entered, provide a default narration based on category/type
        if cleanPayee.isEmpty && cleanNarration.isEmpty {
            if isSplitMode {
                cleanNarration = String(localized: "拆分账单")
            } else if kind == .transfer {
                cleanNarration = String(localized: "转账")
            } else {
                let item = currentCategories.first(where: { $0.id == selectedCategoryID })
                cleanNarration = item?.name ?? (kind == .expense ? String(localized: "支出") : String(localized: "收入"))
            }
        }

        let parsedTags: [String] = (try? LedgerTagRules.parse(tagsText)) ?? []

        let postings: [LedgerTransactionEntryPosting]

        if isSplitMode {
            updateActivePostingAmount()
            for (idx, p) in splitPostings.enumerated() {
                if p.account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errorMessage = String(localized: "第 \(idx + 1) 条分录请选择账户")
                    failureFeedback &+= 1
                    return
                }
            }
            let sum = splitBalanceSum
            if abs(sum) >= 0.01 {
                errorMessage = String(localized: "分录尚未平衡，借贷差额为 \(formattedDecimal(sum))，请点击「配平」")
                failureFeedback &+= 1
                return
            }
            postings = splitPostings.map { p in
                LedgerTransactionEntryPosting(
                    account: p.account,
                    flag: p.flag,
                    amount: p.amount,
                    currency: p.currency.isEmpty ? selectedCurrency : p.currency
                )
            }
        } else {
            guard let amountVal = calculator.evaluatedResult, amountVal > 0 else {
                errorMessage = String(localized: "请输入有效金额")
                failureFeedback &+= 1
                return
            }

            let amountText = ExactBookkeepingAmount.text(amountVal)
            let negativeAmountText = ExactBookkeepingAmount.text(-amountVal)

            if kind == .transfer && transferSourceAccount == transferTargetAccount {
                errorMessage = String(localized: "转出和转入账户不能相同")
                failureFeedback &+= 1
                return
            }

            switch kind {
            case .expense:
                let expAcc = resolveExpenseAccount()
                let fundingAcc = assetAccount
                postings = [
                    LedgerTransactionEntryPosting(account: expAcc, amount: amountText, currency: selectedCurrency),
                    LedgerTransactionEntryPosting(account: fundingAcc, amount: negativeAmountText, currency: selectedCurrency)
                ]
            case .income:
                let incAcc = resolveIncomeAccount()
                let receivingAcc = assetAccount
                postings = [
                    LedgerTransactionEntryPosting(account: incAcc, amount: negativeAmountText, currency: selectedCurrency),
                    LedgerTransactionEntryPosting(account: receivingAcc, amount: amountText, currency: selectedCurrency)
                ]
            case .transfer:
                postings = [
                    LedgerTransactionEntryPosting(account: transferTargetAccount, amount: amountText, currency: selectedCurrency),
                    LedgerTransactionEntryPosting(account: transferSourceAccount, amount: negativeAmountText, currency: selectedCurrency)
                ]
            }
        }

        // An edit keeps what this editor does not show: metadata such as the
        // import keys orderId and statementHash, ^links, and posting flags.
        // Dropping them would let the next import of the same bill add the
        // transaction again.
        let baseline = transaction?.editableEntry
        let originalPostings = baseline?.postings ?? []
        let matches = TransactionEditorView.matchedPostingIndices(
            newAccounts: postings.map(\.account), originalAccounts: originalPostings.map(\.account))
        let entryPostings = zip(postings, matches).map { posting, match -> LedgerTransactionEntryPosting in
            guard posting.flag == nil, let match, let flag = originalPostings[match].flag else { return posting }
            return LedgerTransactionEntryPosting(
                account: posting.account,
                flag: flag,
                amount: posting.amount,
                currency: posting.currency,
                costKind: posting.costKind,
                costAmount: posting.costAmount,
                costCurrency: posting.costCurrency,
                costSpec: posting.costSpec,
                priceKind: posting.priceKind,
                priceAmount: posting.priceAmount,
                priceCurrency: posting.priceCurrency
            )
        }
        let entry = LedgerTransactionEntry(
            date: Self.formatDate(date),
            flag: baseline?.flag,
            payee: cleanPayee,
            narration: cleanNarration,
            metadata: transaction.map { baseline?.metadata ?? $0.metadata ?? [:] } ?? [:],
            tags: parsedTags,
            links: baseline?.links ?? [],
            postings: entryPostings
        )

        if !isSplitMode && kind == .transfer {
            CookieTransferMemory.save(source: transferSourceAccount, target: transferTargetAccount)
        } else if !isSplitMode {
            CookieFundingMemory.save(assetAccount)
        }

        saving = true
        do {
            if transaction == nil, let repository = session.localRepository {
                preparedEntry = entry
                preparedBookkeeping = try await repository.prepareBookkeeping(.manual(entry))
                saving = false
                return
            }
            try await onSave(entry)
            LedgerFeedback.success()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            failureFeedback &+= 1
        }
        saving = false
    }

    private static func formatDate(_ date: Date) -> String {
        LedgerDayFormat.string(from: date)
    }
}

// MARK: - Transaction Editor View

/// The account the last fast expense or income was paid from or into, so the
/// next entry starts there instead of on a guessed asset account.
enum CookieFundingMemory {
    private static let key = "ledger.fastEntry.lastFundingAccount"

    static func load(validAccounts: Set<String>, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key).flatMap { validAccounts.contains($0) ? $0 : nil }
    }

    static func save(_ account: String, defaults: UserDefaults = .standard) {
        guard !account.isEmpty else { return }
        defaults.set(account, forKey: key)
    }

    /// The stored account unchecked; Shortcuts validates it against its ledger.
    static func rawValue(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key)
    }
}

/// Remembers the last transfer route so new transfers start from the accounts
/// the user actually moves money between instead of the first asset account.
enum CookieTransferMemory {
    private static let sourceKey = "ledger.fastEntry.lastTransferSource"
    private static let targetKey = "ledger.fastEntry.lastTransferTarget"

    static func load(
        validAccounts: Set<String>,
        defaults: UserDefaults = .standard
    ) -> (source: String?, target: String?) {
        let source = defaults.string(forKey: sourceKey).flatMap { validAccounts.contains($0) ? $0 : nil }
        var target = defaults.string(forKey: targetKey).flatMap { validAccounts.contains($0) ? $0 : nil }
        if target == source { target = nil }
        return (source, target)
    }

    static func save(source: String, target: String, defaults: UserDefaults = .standard) {
        guard !source.isEmpty, !target.isEmpty, source != target else { return }
        defaults.set(source, forKey: sourceKey)
        defaults.set(target, forKey: targetKey)
    }
}
