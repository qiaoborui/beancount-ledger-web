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
    @FocusState private var focused: Bool

    private var moving: Bool { !request.givers.isEmpty }
    private var giver: LedgerBudgetLine? { request.givers.first { $0.key == from } }
    private var units: Int { LedgerBudgetInput.minorUnits(amount) ?? 0 }
    private var canSave: Bool { !busy && units > 0 && (!moving || giver != nil) }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: request.line.currency, home: request.line.currency, visible: session.amountsVisible)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                    if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                    LedgerCard {
                        if !moving {
                            LedgerCardSegments(options: [false, true], selection: $less,
                                               title: { $0 ? String(localized: "减") : String(localized: "加") },
                                               identifier: { $0 ? "budget-adjust-less" : "budget-adjust-more" })
                                .padding(LedgerSpace.medium)
                        }
                        LedgerCardField(title: String(localized: "金额")) {
                            TextField("0", text: $amount)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit()
                                .focused($focused)
                                .accessibilityIdentifier("budget-adjust-amount")
                            Text(verbatim: request.line.currency).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    if moving { giverCard }
                    Text(result).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, LedgerSpace.card)
                    Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "保存"), loading: busy) }
                        .buttonStyle(.plain)
                        .disabled(!canSave)
                        .opacity(canSave || busy ? 1 : 0.4)
                        .padding(.top, LedgerSpace.small)
                        .accessibilityIdentifier("budget-adjust-save")
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.vertical, LedgerSpace.small)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .navigationTitle(moving ? "从别的预算挪" : "这一期加减")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy).accessibilityLabel("取消")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(busy)
        .onAppear {
            if request.givers.count == 1 { from = request.givers[0].key }
            focused = true
        }
    }

    private var giverCard: some View {
        let names = LedgerBudgetNames(session)
        return LedgerCard {
            ForEach(request.givers) { line in
                Button { (from, focused) = (line.key, false) } label: {
                    LedgerCardRow(systemImage: names.icon(line), title: names.title(line), detail: String(localized: "剩 \(figure(line.remaining))")) {
                        if from == line.key {
                            Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(BalancedPalette.ink)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(from == line.key ? .isSelected : [])
                .accessibilityIdentifier("budget-giver-" + line.key)
            }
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
            ScrollView {
                VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                    if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(total) 条合成 \(after) 条").balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                        Text("按大类合起来，大类下面的支出都算进去，以后新开的小类也算。")
                            .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, LedgerSpace.small)
                    LedgerCard { ForEach(request.groups) { row($0) } }
                    Text("从这个月起生效，以前的预算不变。金额先按原来的相加，之后随时能改。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.bottom, LedgerSpace.section)
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) { buttons(after) }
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

    private func row(_ merge: LedgerBudgetMerge) -> some View {
        let names = LedgerBudgetNames(session), on = !skipped.contains(merge.id)
        return Button { if on { skipped.insert(merge.id) } else { skipped.remove(merge.id) } } label: {
            LedgerCardRow(systemImage: names.icon(merge.account), title: names.title(merge.account),
                          detail: merge.lines.map { names.title($0.key) }.joined(separator: "、")) {
                HStack(spacing: LedgerSpace.medium) {
                    Text(LedgerBudgetText.figure(merge.amount, currency: merge.currency, home: request.report.currency, visible: session.amountsVisible))
                        .balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 18))
                        .foregroundStyle(on ? BalancedPalette.ink : BalancedPalette.edge)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("budget-merge-" + merge.account)
    }

    private func buttons(_ after: Int) -> some View {
        HStack(spacing: LedgerSpace.small) {
            Button { session.declineBudgetTidy(); dismiss() } label: {
                Text("先不动").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityHint("不再提示合并")
            .accessibilityIdentifier("budget-tidy-decline")
            Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "合成 \(after) 条"), loading: busy) }
                .buttonStyle(.plain)
                .disabled(busy || chosen.isEmpty)
                .opacity(chosen.isEmpty ? 0.4 : 1)
                .accessibilityIdentifier("budget-tidy-save")
        }
        .padding(.horizontal, LedgerSpace.page)
        .padding(.vertical, LedgerSpace.small)
        .background(BalancedPalette.page)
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
        let names = LedgerBudgetNames(session)
        ScrollView {
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                if readable {
                    if report.unbudgeted.isEmpty {
                        BalancedEmptyState(glyph: "checkmark", title: String(localized: "都有预算管了"),
                                           detail: String(localized: "本月的支出都算在某条预算里。"))
                    } else {
                        Text(session.canEditBudgets ? "本月没有算进任何预算的支出。点一类，给它加一条。" : "本月没有算进任何预算的支出。")
                            .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, LedgerSpace.medium)
                        LedgerCard {
                            ForEach(report.unbudgeted) { item in
                                Button { editing = LedgerBudgetEditRequest(report: report, account: item.account) } label: {
                                    LedgerCardRow(systemImage: names.icon(item.account), title: names.title(item.account)) {
                                        HStack(spacing: 6) {
                                            Text(LedgerBudgetText.figure(item.amount, currency: report.currency, home: report.currency,
                                                                         visible: session.amountsVisible))
                                                .balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                                            if session.canEditBudgets { LedgerCardChevron() }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(!session.canEditBudgets)
                                .accessibilityIdentifier("budget-unbudgeted-" + item.account)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
            .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .ledgerSubpageChrome(String(localized: "没有预算管的支出"))
        .environment(\.ledgerBarlessPush, true)
        .task(id: "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)") {
            guard readable, let next = try? await session.budget(), !Task.isCancelled else { return }
            latest = next.report
        }
        .sheet(item: $editing) { LedgerBudgetEditor(request: $0).ledgerPrivacyProtectedSheet() }
    }
}
