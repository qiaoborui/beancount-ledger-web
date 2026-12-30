import SwiftUI

// MARK: - More or less for one period

struct LedgerBudgetAdjustRequest: Identifiable {
    let id = UUID()
    let line: LedgerBudgetLine
    /// Budgets that can give some up; empty adds or takes away.
    let givers: [LedgerBudgetLine]
    let sources: [String]
}

/// Changes what one period has, and nothing after it.
struct LedgerBudgetAdjustView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let request: LedgerBudgetAdjustRequest

    @State private var amount = ""
    @State private var less = false
    @State private var from = ""
    @State private var busy = false
    @State private var errorMessage: String?

    private var moving: Bool { !request.givers.isEmpty }
    private var giver: LedgerBudgetLine? { request.givers.first { $0.key == from } }
    private var units: Int { LedgerBudgetInput.minorUnits(amount) ?? 0 }
    private var canSave: Bool { !busy && units > 0 && (!moving || giver != nil) }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: request.line.currency, home: request.line.currency, visible: session.amountsVisible)
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, top: LedgerSpace.small, bottom: 2 * LedgerSpace.small, parts: parts, dock: LedgerUICardDock(
                id: "budget-adjust-save", title: String(localized: "保存"), enabled: canSave || busy, busy: busy, rides: true,
                tap: LedgerUIFormAction { Task { await save() } }))
            .ledgerToast($errorMessage)
            .navigationTitle(moving ? "从别的预算挪" : "这一期加减")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy).accessibilityLabel("取消")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(busy)
        .onAppear {
            if request.givers.count == 1 { from = request.givers[0].key }
        }
    }

    private var parts: [LedgerUICardPart] {
        var amountCard: [LedgerUICardItem] = []
        if !moving {
            amountCard.append(.choice(LedgerUICardChoice(
                id: "sign", titles: [String(localized: "加"), String(localized: "减")], identifiers: ["budget-adjust-more", "budget-adjust-less"],
                chosen: less ? 1 : 0, choose: LedgerUIFormAction { less = $0 == 1 })))
        }
        amountCard.append(.field(LedgerUICardField(
            id: "budget-adjust-amount", title: String(localized: "金额"),
            control: .text(amount, placeholder: "0", kind: .amount, suffix: request.line.currency), grand: true, write: LedgerUIFormAction { amount = $0 })))
        var parts: [LedgerUICardPart] = [.card(id: "amount", amountCard)]
        if moving { parts.append(.card(id: "givers", givers, gap: LedgerSpace.medium)) }
        parts.append(.content(id: "result", LedgerUIFormWords(
            text: result, insets: NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card), figures: true),
            gap: LedgerSpace.medium))
        return parts
    }

    private var givers: [LedgerUICardItem] {
        let names = LedgerBudgetNames(session)
        return request.givers.map { line -> LedgerUICardItem in
            .entry(LedgerUICardEntry(
                id: "budget-giver-" + line.key, symbol: names.icon(line), title: names.title(line),
                detail: String(localized: "剩 \(figure(line.remaining))"),
                mark: from == line.key ? LedgerUICardEntry.Mark(symbol: "checkmark", size: 14, strong: true) : nil, selected: from == line.key,
                tap: LedgerUIFormAction {
                    from = line.key
                    LedgerUI.endEditing()
                }))
        }
    }

    private var result: String {
        let change = less ? -units : units
        let after = String(localized: "这一期变成 \(figure(request.line.limit + change))，下一期还是 \(figure(request.line.amount))。")
        guard let giver, units > giver.remaining else { return after }
        return after + String(localized: "\(LedgerBudgetNames(session).title(giver))会超支。")
    }

    private func save() async {
        guard canSave else { return }
        busy = true
        defer { busy = false }
        // Kept within the days of the period, for one that has not begun.
        let day = min(max(LedgerDateRange.today(now: session.now), request.line.start), request.line.end)
        do {
            try await session.saveBudgets([.adjust(request.line.key, amount: less ? -units : units, day: day, from: giver?.key)],
                                          sources: request.sources)
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Merging

struct LedgerBudgetTidyRequest: Identifiable {
    let id = UUID()
    let report: LedgerBudgetReport
    let groups: [LedgerBudgetMerge]

    static func count(_ total: Int, merging groups: [LedgerBudgetMerge]) -> Int {
        groups.reduce(total) { $0 - $1.lines.count + 1 }
    }
}

/// Offers one budget for a category in place of one for each subcategory.
struct LedgerBudgetTidyView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let request: LedgerBudgetTidyRequest

    @State private var skipped: Set<String> = []
    @State private var busy = false
    @State private var errorMessage: String?

    private var chosen: [LedgerBudgetMerge] { request.groups.filter { !skipped.contains($0.id) } }

    var body: some View {
        let total = request.report.budgets.count, after = LedgerBudgetTidyRequest.count(total, merging: chosen)
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, bottom: LedgerSpace.section + LedgerSpace.small, parts: parts(total, after))
            .ledgerToast($errorMessage)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LedgerUIFormContentHost(content: LedgerUIBudgetTidyFoot(
                    title: String(localized: "合成 \(after) 条"), busy: busy, ready: !chosen.isEmpty,
                    decline: LedgerUIFormAction { session.declineBudgetTidy(); dismiss() }, save: LedgerUIFormAction { Task { await save() } }))
                .background(BalancedPalette.page.ignoresSafeArea())
            }
            .navigationTitle("整理预算")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy).accessibilityLabel("取消")
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func parts(_ total: Int, _ after: Int) -> [LedgerUICardPart] {
        let sides = NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: 0, bottom: LedgerSpace.small, trailing: 0)
        return [
            .content(id: "intro", LedgerUIBudgetIntro(
                title: String(localized: "\(total) 条合成 \(after) 条"),
                detail: String(localized: "按大类合起来，大类下面的支出都算进去，以后新开的小类也算。"), insets: sides)),
            .card(id: "merges", request.groups.map(row), gap: LedgerSpace.medium),
            .content(id: "note", LedgerUIFormWords(
                text: String(localized: "从这个月起生效，以前的预算不变。金额先按原来的相加，之后随时能改。"), insets: .zero), gap: LedgerSpace.medium),
        ]
    }

    private func row(_ merge: LedgerBudgetMerge) -> LedgerUICardItem {
        let names = LedgerBudgetNames(session), on = !skipped.contains(merge.id)
        return .entry(LedgerUICardEntry(
            id: "budget-merge-" + merge.account, symbol: names.icon(merge.account), title: names.title(merge.account),
            detail: merge.lines.map { names.title($0.key) }.joined(separator: "、"),
            value: LedgerBudgetText.figure(merge.amount, currency: merge.currency, home: request.report.currency, visible: session.amountsVisible),
            strong: false,
            mark: LedgerUICardEntry.Mark(symbol: on ? "checkmark.circle.fill" : "circle", size: 18, token: on ? .ink : .edge), selected: on,
            tap: LedgerUIFormAction { if on { skipped.insert(merge.id) } else { skipped.remove(merge.id) } }))
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.saveBudgets(chosen.map { .merge($0) }, sources: request.report.sources)
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - What no budget covers

struct LedgerBudgetUnbudgetedView: View {
    @EnvironmentObject private var session: LedgerSession
    private let opened: LedgerBudgetReport
    @State private var latest: LedgerBudgetReport?
    @State private var editing: LedgerBudgetEditRequest?

    init(report: LedgerBudgetReport) { opened = report }

    private var report: LedgerBudgetReport { latest ?? opened }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }

    var body: some View {
        LedgerUICardFormPage(margin: LedgerSpace.page, bottom: LedgerSpace.section, parts: parts)
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerSubpageChrome(String(localized: "没有预算管的支出"))
        .environment(\.ledgerBarlessPush, true)
        .task(id: "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)") {
            guard readable, let next = try? await session.budget(), !Task.isCancelled else { return }
            latest = next.report
        }
        .sheet(item: $editing) { LedgerBudgetEditor(request: $0).ledgerPrivacyProtectedSheet() }
    }

    private var parts: [LedgerUICardPart] {
        guard readable else { return [] }
        if report.unbudgeted.isEmpty {
            return [.content(id: "none", LedgerUIEmptyNote(symbol: "checkmark", title: String(localized: "都有预算管了"),
                                                           detail: String(localized: "本月的支出都算在某条预算里。")))]
        }
        let names = LedgerBudgetNames(session), editable = session.canEditBudgets
        let words = editable ? String(localized: "本月没有算进任何预算的支出。点一类，给它加一条。") : String(localized: "本月没有算进任何预算的支出。")
        let rows = report.unbudgeted.map { item -> LedgerUICardItem in
            .entry(LedgerUICardEntry(
                id: "budget-unbudgeted-" + item.account, symbol: names.icon(item.account), title: names.title(item.account),
                value: LedgerBudgetText.figure(item.amount, currency: report.currency, home: report.currency, visible: session.amountsVisible),
                strong: false, chevron: editable, spacing: 6,
                tap: editable ? LedgerUIFormAction { editing = LedgerBudgetEditRequest(report: report, account: item.account) } : nil))
        }
        return [
            .content(id: "words", LedgerUIFormWords(
                text: words, token: .secondary, insets: NSDirectionalEdgeInsets(top: LedgerSpace.medium, leading: 0, bottom: 0, trailing: 0),
                size: LedgerType.body)),
            .card(id: "accounts", rows, gap: LedgerSpace.medium),
        ]
    }
}
