import SwiftUI

struct LedgerCashFlowEditRequest: Identifiable {
    let id = UUID()
    let report: LedgerCashFlowReport
    /// The one to change; nil adds one.
    var planned: LedgerCashFlowPlanned?
}

/// 加一笔预计: something not in the ledger that will come in or go out, and
/// what the balance looks like with it.
struct LedgerCashFlowEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let request: LedgerCashFlowEditRequest

    @State private var draft: LedgerCashFlowDraft
    @State private var amount: String
    @State private var date: Date
    @State private var busy = false
    @State private var deleting = false
    @State private var errorMessage: String?
    @FocusState private var focused: Field?

    private enum Field { case name, amount }

    init(request: LedgerCashFlowEditRequest) {
        self.request = request
        let draft = request.planned.map { LedgerCashFlowDraft($0) }
            ?? LedgerCashFlowDraft(currency: request.report.currency, added: request.report.date)
        _draft = State(initialValue: draft)
        _amount = State(initialValue: draft.amount == 0 ? "" : LedgerBudgetInput.field(minorUnits: draft.amount))
        let start = draft.date.isEmpty ? LedgerWidgetDates.adding(7, to: request.report.date) : draft.date
        _date = State(initialValue: LedgerDateRange.parse(start) ?? Date())
    }

    /// The draft with the fields that are typed or picked apart from it.
    private var filled: LedgerCashFlowDraft {
        var filled = draft
        filled.amount = LedgerBudgetInput.minorUnits(amount) ?? 0
        filled.date = LedgerDateRange.format(date)
        return filled
    }

    private var canSave: Bool { !busy && filled.isComplete }
    private var firstDay: Date {
        let tomorrow = LedgerDateRange.parse(LedgerWidgetDates.adding(1, to: request.report.date)) ?? Date()
        // One that is late keeps its day.
        return min(tomorrow, request.planned.flatMap { LedgerDateRange.parse($0.date) } ?? tomorrow)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    details
                    Text("只用来预测，不会记进账本的收支。等真的发生了，记下那一笔，这条就自动划掉。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, LedgerSpace.card).padding(.top, LedgerSpace.small)
                    preview
                    if request.planned != nil {
                        Button { deleting = true } label: {
                            Text("删除这一笔").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.expense)
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .padding(.top, LedgerSpace.page)
                        .accessibilityIdentifier("cash-flow-delete")
                    }
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.top, 6)
                .padding(.bottom, LedgerSpace.section)
            }
            .ledgerToast($errorMessage)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "保存"), loading: busy) }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                    .opacity(canSave || busy ? 1 : 0.4)
                    .padding(.horizontal, LedgerSpace.page)
                    .padding(.vertical, LedgerSpace.small)
                    .background(BalancedPalette.page)
                    .accessibilityIdentifier("cash-flow-save")
            }
            .navigationTitle(request.planned == nil ? "加一笔预计" : "编辑预计")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("cash-flow-cancel")
                }
            }
            .alert("删除这一笔预计？", isPresented: $deleting) {
                Button("删除", role: .destructive) { Task { await delete() } }
                    .accessibilityIdentifier("cash-flow-delete-confirm")
                Button("取消", role: .cancel) { }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear { if request.planned == nil { focused = .name } }
    }

    private var header: some View {
        VStack(spacing: 2) {
            TextField("例如：车险", text: $draft.name)
                .balancedFont(size: LedgerType.title, weight: .semibold)
                .multilineTextAlignment(.center)
                .focused($focused, equals: .name)
                .submitLabel(.next)
                .onSubmit { focused = .amount }
                .frame(minHeight: 44)
                .accessibilityLabel("名称")
                .accessibilityIdentifier("cash-flow-name")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: MoneyText.currencySymbol(for: draft.currency)).balancedFont(size: LedgerType.title, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(minWidth: 44, alignment: .trailing)
                TextField("0", text: $amount)
                    .keyboardType(.decimalPad)
                    .balancedFont(size: LedgerType.hero, weight: .medium).monospacedDigit()
                    .fixedSize()
                    .focused($focused, equals: .amount)
                    .foregroundStyle(LedgerBudgetInput.minorUnits(amount) == nil ? BalancedPalette.expense : BalancedPalette.ink)
                    .accessibilityLabel("金额")
                    .accessibilityIdentifier("cash-flow-amount")
                // As wide as the currency, so the number stays in the middle.
                Color.clear.frame(width: 44, height: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, LedgerSpace.page)
    }

    private var details: some View {
        LedgerCard {
            LedgerCardSegments(options: [false, true], selection: $draft.isIncome,
                               title: { $0 ? String(localized: "收入") : String(localized: "支出") },
                               identifier: { $0 ? "cash-flow-income" : "cash-flow-expense" })
                .padding(LedgerSpace.medium)
            LedgerCardField(title: String(localized: "哪天")) {
                DatePicker("哪天", selection: $date, in: firstDay..., displayedComponents: .date).labelsHidden().recurringControlSize()
                    .accessibilityIdentifier("cash-flow-date")
            }
            LedgerCardField(title: String(localized: "每年都有")) {
                Toggle(isOn: $draft.yearly) { EmptyView() }.toggleStyle(BalancedToggleStyle())
                    .accessibilityLabel("每年都有")
                    .accessibilityIdentifier("cash-flow-yearly")
            }
        }
    }

    // MARK: Preview

    /// Only in the page's own currency: a foreign sum is valued by the engine.
    @ViewBuilder private var preview: some View {
        let draft = filled
        if draft.amount > 0, draft.currency == request.report.currency {
            let forecast = LedgerCashFlowForecast(request.report, settings: session.cashFlowSettings, span: request.report.daily.days.count,
                                                  extra: draft.item)
            LedgerEventHeading(title: String(localized: "加上以后")).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            if let day = forecast.days.first(where: { $0.offset > 0 && $0.date >= draft.date }) {
                // Until a month after it: a year ahead says little about this one.
                let lowest = forecast.lowest(within: max(LedgerCashFlowScreen.near, day.offset + 31))
                LedgerCard {
                    previewRow(String(localized: "\(LedgerEventText.monthDay(day.date))剩"), day, forecast)
                    previewRow(lowest.offset == 0 ? String(localized: "最低，今天") : String(localized: "最低，\(LedgerEventText.monthDay(lowest.date))"),
                               lowest, forecast)
                }
                .accessibilityIdentifier("cash-flow-preview")
            } else {
                Text("在一年以后，到时候才会算进来。").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
            }
        }
    }

    private func previewRow(_ title: String, _ day: LedgerCashFlowForecast.Day, _ forecast: LedgerCashFlowForecast) -> some View {
        LedgerCardField(title: title) {
            Text(LedgerCashFlowText.figure(day.balance, currency: forecast.currency, visible: session.amountsVisible))
                .monospacedDigit()
                .foregroundStyle(day.balance < forecast.floor ? BalancedPalette.expense : BalancedPalette.ink)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Changes

    private func save() async {
        guard canSave else { return }
        let draft = filled, replacing = request.planned != nil
        await write { try await session.saveCashFlow(draft, replacing: replacing) }
    }

    private func delete() async {
        guard let planned = request.planned else { return }
        await write { try await session.removeCashFlow(id: planned.id) }
    }

    private func write(_ change: () async throws -> Void) async {
        guard !busy else { return }
        focused = nil
        busy = true
        defer { busy = false }
        do {
            try await change()
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
