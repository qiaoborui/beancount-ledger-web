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
            LedgerUICardFormPage(margin: LedgerSpace.page, top: 6, bottom: LedgerSpace.section, parts: parts, dock: LedgerUICardDock(
                id: "cash-flow-save", title: String(localized: "保存"), enabled: canSave || busy, busy: busy, rides: true,
                tap: LedgerUIFormAction { Task { await save() } }))
            .ledgerToast($errorMessage)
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
    }

    // MARK: Content

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .content(id: "header", LedgerUIBudgetAmount(
                prefix: "cash-flow", name: draft.name, suggestion: String(localized: "例如：车险"), amount: amount,
                valid: LedgerBudgetInput.minorUnits(amount) != nil, currency: draft.currency, begins: request.planned == nil ? .name : nil,
                rename: LedgerUIFormAction { draft.name = $0 }, write: LedgerUIFormAction { amount = $0 })),
            .card(id: "details", details),
            .content(id: "note", LedgerUIFormWords(
                text: String(localized: "只用来预测，不会记进账本的收支。等真的发生了，记下那一笔，这条就自动划掉。"),
                insets: NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)), gap: LedgerSpace.small),
        ]
        parts += preview
        if request.planned != nil {
            parts.append(.plain(id: "cash-flow-delete", title: String(localized: "删除这一笔"), token: .expense, enabled: !busy, gap: LedgerSpace.page,
                                tap: LedgerUIFormAction { deleting = true }))
        }
        return parts
    }

    private var details: [LedgerUICardItem] {
        [
            .choice(LedgerUICardChoice(
                id: "kind", titles: [String(localized: "支出"), String(localized: "收入")], identifiers: ["cash-flow-expense", "cash-flow-income"],
                chosen: draft.isIncome ? 1 : 0, choose: LedgerUIFormAction { draft.isIncome = $0 == 1 })),
            .field(LedgerUICardField(id: "cash-flow-date", title: String(localized: "哪天"), control: .date(date), earliest: firstDay,
                                     pick: LedgerUIFormAction { date = $0 })),
            .field(LedgerUICardField(id: "cash-flow-yearly", title: String(localized: "每年都有"), control: .toggle(draft.yearly), own: true,
                                     set: LedgerUIFormAction { draft.yearly = $0 })),
        ]
    }

    // MARK: Preview

    /// Only in the page's own currency: a foreign sum is valued by the engine.
    private var preview: [LedgerUICardPart] {
        let draft = filled
        guard draft.amount > 0, draft.currency == request.report.currency else { return [] }
        let forecast = LedgerCashFlowForecast(request.report, settings: session.cashFlowSettings, span: request.report.daily.days.count,
                                              extra: draft.item)
        let heading = LedgerUICardPart.content(id: "preview-heading", LedgerUIEventHeading(
            title: String(localized: "加上以后"), insets: NSDirectionalEdgeInsets(top: 28, leading: 0, bottom: LedgerSpace.medium, trailing: 0)))
        guard let day = forecast.days.first(where: { $0.offset > 0 && $0.date >= draft.date }) else {
            return [heading, .content(id: "far", LedgerUIFormWords(
                text: String(localized: "在一年以后，到时候才会算进来。"), token: .secondary, insets: .zero, size: LedgerType.body))]
        }
        // Until a month after it: a year ahead says little about this one.
        let lowest = forecast.lowest(within: max(LedgerCashFlowScreen.near, day.offset + 31))
        return [heading, .card(id: "preview", [
            row("day", String(localized: "\(LedgerEventText.monthDay(day.date))剩"), day, forecast),
            row("lowest", lowest.offset == 0 ? String(localized: "最低，今天") : String(localized: "最低，\(LedgerEventText.monthDay(lowest.date))"),
                lowest, forecast),
        ])]
    }

    private func row(_ id: String, _ title: String, _ day: LedgerCashFlowForecast.Day, _ forecast: LedgerCashFlowForecast) -> LedgerUICardItem {
        .entry(LedgerUICardEntry(
            id: "cash-flow-preview-" + id, title: title,
            value: LedgerCashFlowText.figure(day.balance, currency: forecast.currency, visible: session.amountsVisible),
            token: day.balance < forecast.floor ? .expense : .ink, strong: false))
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
        LedgerUI.endEditing()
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
