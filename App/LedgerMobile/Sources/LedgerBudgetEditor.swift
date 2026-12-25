import SwiftUI

/// Every budget on one page, each beside what the category usually costs.
struct LedgerBudgetEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let overview: LedgerBudgetOverview
    var seeds: [LedgerBudgetEditRequest.Seed] = []
    /// The category whose field opens focused.
    var focus: String?

    private struct Row: Identifiable, Equatable {
        let account: String
        var text: String
        /// nil for a category without a budget so far.
        let line: LedgerBudgetLine?
        let currency: String
        var id: String { account }
        var minorUnits: Int? { LedgerBudgetInput.minorUnits(text) }
    }

    @State private var rows: [Row] = []
    @State private var scope = LedgerBudgetScope.onward
    @State private var picking = false
    @State private var prepared = false
    @State private var busy = false
    @State private var errorMessage: String?
    @FocusState private var focused: String?

    private var report: LedgerBudgetReport { overview.report }
    private var fixed: [String: LedgerBudgetFixed] {
        Dictionary(overview.fixed.map { ($0.line.account, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var changes: [LedgerBudgetChange] {
        rows.compactMap { row in
            guard let units = row.minorUnits else { return nil }
            if let line = row.line {
                // Compared as written, so opening the page changes nothing.
                guard row.text != LedgerBudgetInput.field(line.number) else { return nil }
            } else if units == 0 {
                return nil
            }
            return LedgerBudgetChange(account: row.account, number: LedgerBudgetInput.number(minorUnits: units), currency: row.currency,
                                      previous: row.line.map { .init(number: $0.number, currency: $0.nativeCurrency) })
        }
    }

    private var canSave: Bool { !busy && !changes.isEmpty && rows.allSatisfy { $0.minorUnits != nil } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, LedgerSpace.medium) }
                    header
                    let fixed = fixed
                    group(String(localized: "日常"), trailing: String(localized: "每月"), rows: rows.filter { fixed[$0.account] == nil })
                    group(String(localized: "固定"), trailing: String(localized: "来自周期记账"), rows: rows.filter { fixed[$0.account] != nil })
                    addButton
                    scopeCard
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.top, 6)
                .padding(.bottom, LedgerSpace.section)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                // The keyboard's 完成 floats over this place.
                if focused == nil {
                    Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "保存"), loading: busy) }
                        .buttonStyle(.plain)
                        .disabled(!canSave)
                        .opacity(canSave || busy ? 1 : 0.4)
                        .padding(.horizontal, LedgerSpace.page)
                        .padding(.vertical, LedgerSpace.small)
                        .background(BalancedPalette.page)
                        .accessibilityIdentifier("budget-save")
                }
            }
            .navigationTitle("编辑预算")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("budget-cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = nil }
                }
            }
            .sheet(isPresented: $picking) { picker.ledgerPrivacyProtectedSheet() }
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
    }

    // MARK: Parts

    /// The rows in the page's currency; one without a price is left out.
    private var total: Int {
        rows.reduce(0) { sum, row in
            guard let units = row.minorUnits else { return sum }
            if row.currency == report.currency { return sum + units }
            guard let line = row.line, line.valued, let native = LedgerBudgetInput.minorUnits(line.number, decimalSeparator: "."),
                  native > 0 else { return sum }
            return sum + Int((Double(units) * Double(line.amount) / Double(native)).rounded())
        }
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: report.currency, visible: session.amountsVisible)
    }

    private func average(_ row: Row) -> Int? { row.line.map { report.average($0.spending) } ?? report.average(account: row.account) }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("每月合计").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            BalancedAmount(minorUnits: total, currency: report.currency, size: LedgerType.hero, showsCurrency: true, currencyScale: 0.62)
            let averages = rows.compactMap(average)
            if !averages.isEmpty {
                Text("这些分类近 3 个月平均每月花 \(figure(averages.reduce(0, +)))")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
        }
        .padding(.top, LedgerSpace.small)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func group(_ title: String, trailing: String, rows: [Row]) -> some View {
        if !rows.isEmpty {
            LedgerEventHeading(title: title, trailing: trailing).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard { ForEach(rows) { field($0) } }
        }
    }

    private func field(_ row: Row) -> some View {
        let names = LedgerBudgetNames(session), title = names.title(row.account)
        let rules = fixed[row.account]?.ruleNames.joined(separator: "、")
        let detail = rules ?? average(row).map { String(localized: "近 3 个月平均 \(figure($0))") }
        return LedgerCardRow(systemImage: names.icon(row.account), title: title, detail: detail) {
            HStack(spacing: 6) {
                if row.currency != report.currency {
                    Text(verbatim: row.currency).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                TextField("不设", text: binding(row.account))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .balancedFont(size: LedgerType.body, weight: .medium)
                    .monospacedDigit()
                    .focused($focused, equals: row.account)
                    .padding(.horizontal, LedgerSpace.medium)
                    .frame(width: 96, height: 40)
                    .background(focused == row.account ? BalancedPalette.page : LedgerCardPalette.well,
                                in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                            .strokeBorder(row.minorUnits == nil ? BalancedPalette.expense : focused == row.account ? BalancedPalette.ink : .clear)
                    }
                    .accessibilityLabel(String(localized: "\(title)每月预算"))
                    .accessibilityIdentifier("budget-field-" + row.account)
            }
        }
    }

    private func binding(_ account: String) -> Binding<String> {
        Binding(get: { rows.first { $0.account == account }?.text ?? "" }, set: { text in
            if let index = rows.firstIndex(where: { $0.account == account }) { rows[index].text = text }
        })
    }

    private var addButton: some View {
        Button { focused = nil; picking = true } label: {
            Text("添加分类").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay {
                    RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous)
                        .strokeBorder(BalancedPalette.edge, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, LedgerSpace.medium)
        .accessibilityIdentifier("budget-add-category")
    }

    private var scopeCard: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            LedgerCard {
                LedgerCardSegments(options: LedgerBudgetScope.allCases, selection: $scope, title: { option in
                    option == .onward ? String(localized: "以后每月") : String(localized: "只改 \(LedgerBudgetText.monthNumber(report.month))")
                }, identifier: { "budget-scope-\($0.rawValue)" })
                .padding(LedgerSpace.medium)
            }
            Text(scope == .onward ? "从这个月起都按新的数。清空金额就不再设预算。" : "只这个月按新的数，下个月回到原来的。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LedgerSpace.card)
        }
        .padding(.top, LedgerSpace.medium)
    }

    private var picker: some View {
        NavigationStack {
            LedgerAccountPicker(closes: true, title: String(localized: "添加分类"),
                accounts: LedgerBudgetNames(session).choices(besides: Set(rows.map(\.account))),
                selection: Binding(get: { "" }, set: { add($0) }))
        }
    }

    // MARK: Changes

    private func add(_ account: String) {
        guard account.hasPrefix("Expenses:"), !rows.contains(where: { $0.account == account }) else { return }
        rows.append(Row(account: account, text: "", line: nil, currency: report.currency))
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        rows = (overview.everyday + overview.fixed.map(\.line)).map {
            Row(account: $0.account, text: LedgerBudgetInput.field($0.number), line: $0, currency: $0.nativeCurrency)
        }
        for seed in seeds where !rows.contains(where: { $0.account == seed.account }) {
            rows.append(Row(account: seed.account, text: seed.minorUnits > 0 ? LedgerBudgetInput.field(LedgerBudgetInput.number(minorUnits: seed.minorUnits)) : "",
                            line: nil, currency: report.currency))
        }
        focused = focus
    }

    private func save() async {
        guard canSave else { return }
        focused = nil
        busy = true
        defer { busy = false }
        do {
            try await session.saveBudgets(changes, month: report.month, scope: scope, sources: report.sources)
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
