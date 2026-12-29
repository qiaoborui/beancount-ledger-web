import SwiftUI
import UIKit

/// One event settled on its own: what it cost before and during it, each day,
/// where the money went, its documents, and a diary of its days. A 长期标签
/// has the same page without a before and an average.
///
/// The figures are complete all-history aggregates. Only the diary is a page
/// of at most a hundred rows on a local ledger.
struct EventTagReportView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let tag: String
    /// See `EventTagListView.barless`; the sheets that show this page alone
    /// keep the system bar.
    var barless = false

    @State private var sharePresented = false
    @State private var selectedColumn: String?
    @State private var currency: String?
    @State private var record: LedgerEventRecord?
    @State private var documents: LedgerDocumentsSnapshot?
    @State private var documentsReload = 0
    /// As it was when 编辑 was tapped: the page's own figures go while the app is locked.
    @State private var editing: LedgerEvent?
    @State private var removing = false
    @State private var editError: String?
    @State private var aggregate: LocalEventTagReportScan.Result?
    @State private var selectedTransaction: LedgerTransaction?
    @State private var selectedDocument: LedgerDocument?
    /// Where a new attachment comes from, and what it starts with.
    @State private var adding: LedgerDocumentOrigin?
    @State private var window: LocalTransactionWindow.Window?
    @State private var aggregateScope: ReadScope?
    @State private var windowScope: ReadScope?
    @State private var aggregateError: String?
    @State private var windowError: String?
    @State private var windowLoading = false
    @State private var active = false
    @State private var page = 0
    @State private var displayedPage = 0
    @State private var reload = 0
    @State private var export: LocalEventReportExport?
    @State private var exportOwner: LocalEventReportExport?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportID: UUID?
    @State private var exportError: String?

    private struct ReadScope: Equatable {
        let tag: String
        let revision: UUID?
        let invalidation: Int
        let range: LedgerDateRange
        let readable: Bool
        let reload: Int
    }
    private struct ReadRequest: Equatable {
        let scope: ReadScope
        let active: Bool
        let page: Int
    }
    private var scope: ReadScope {
        .init(tag: tag, revision: session.localTransactionPresentationRevision,
            invalidation: session.localGlobalSearchInvalidation, range: session.selectedRange,
            readable: session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
                && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending),
            reload: reload)
    }
    private var request: ReadRequest { .init(scope: scope, active: active, page: page) }
    private var aggregateRequest: ReadRequest { .init(scope: scope, active: active, page: 0) }
    private var documentsRequest: ReadRequest { .init(scope: scope, active: active, page: documentsReload) }
    private var aggregateCurrent: Bool { aggregate != nil && aggregateScope == scope && scope.readable }
    private var windowCurrent: Bool { window != nil && windowScope == scope && scope.readable }

    private var today: String { LedgerDateRange.today(now: session.now) }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    /// The figures of the share card and its text.
    private var report: EventTagReport {
        guard session.isLocal else {
            return EventTagCalculator.generateReport(tag: tag, from: session.visibleTransactions, accountLabels: accountLabels)
        }
        // Only the row window is partial. Totals, categories and daily rhythm
        // are complete EOF aggregates; no caller exports this as a full report.
        let summary = aggregate?.summary
        return EventTagReport(tag: tag, transactions: windowCurrent ? (window?.transactions ?? []) : [],
            totalExpense: summary?.totalExpense ?? 0, totalIncome: summary?.totalIncome ?? 0,
            netSpend: summary?.netSpend ?? 0, currency: summary?.currency ?? "CNY",
            startDate: summary?.startDate, endDate: summary?.endDate,
            daysCount: summary?.daysCount ?? 0, dailyAverage: summary?.dailyAverage ?? 0,
            categoryBreakdown: aggregate?.categoryBreakdown ?? [], dailySeries: aggregate?.dailySeries ?? [])
    }

    private var summary: EventTagSummary? {
        session.isLocal ? (aggregateCurrent ? aggregate?.summary : nil) ?? session.localEventTagSummaries?.first { $0.tag == tag }
            : EventTagCalculator.summarizeAllTags(from: session.visibleTransactions, accountLabels: accountLabels).first { $0.tag == tag }
    }

    private var event: LedgerEvent {
        LedgerEvent(tag: tag, summary: summary, record: aggregateCurrent ? record : record ?? session.localEvents?.records.first { $0.tag == tag }, preferredCurrency: session.ledger?.valuationCurrency)
    }

    private var pageToast: LedgerToast? {
        if let editError { return LedgerToast(message: editError) { self.editError = nil } }
        guard session.isLocal, aggregateCurrent, let aggregateError else { return nil }
        return LedgerToast(message: String(localized: "事件汇总刷新失败：") + aggregateError,
                           action: .init(title: String(localized: "重试")) { reload += 1 })
    }

    var body: some View {
        LedgerUICardFormPage(margin: LedgerSpace.page, bottom: LedgerSpace.section, parts: parts, host: { id in AnyView(hosted(id)) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerToast(pageToast)
        .ledgerSubpageChrome("", actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, barless)
        .modifier(Presentations(view: self))
        .task(id: aggregateRequest) { if session.isLocal { await loadAggregate() } }
        .task(id: request) { if session.isLocal { await loadWindow() } }
        .task(id: documentsRequest) {
            guard active, scope.readable else { return }
            let loaded = try? await session.documents()
            if !Task.isCancelled { documents = loaded }
        }
        .onAppear { active = true }
        .onDisappear {
            active = false
            if export == nil { cancelExport() }
        }
        .onChange(of: scope) { _, value in
            cancelExport()
            if !value.readable {
                aggregate = nil; window = nil; aggregateScope = nil; windowScope = nil
                documents = nil; record = nil
                sharePresented = false
            }
        }
        .onChange(of: tag) { _, _ in page = 0; displayedPage = 0; selectedColumn = nil; currency = nil; record = nil }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in page = 0; displayedPage = 0 }
    }

    /// The sheets, the pushed transaction and the removal's confirmation.
    private struct Presentations: ViewModifier {
        let view: EventTagReportView

        func body(content: Content) -> some View {
            content
                .sheet(isPresented: view.$sharePresented) {
                    // Totals and category shares always come from the complete aggregate.
                    // The local transaction list is a bounded window, so the sheet labels
                    // it as a preview and points at the complete Markdown file export.
                    EventReportShareSheet(report: view.report, accountLabels: view.accountLabels,
                        completeTransactionCount: view.session.isLocal ? view.aggregate?.summary.transactionCount : nil)
                        .ledgerPrivacyProtectedSheet()
                }
                .sheet(item: view.$export, onDismiss: view.cancelExport) { value in
                    NavigationStack {
                        VStack(spacing: 16) {
                            Text("完整事件 Markdown").font(.headline)
                            Text("共 \(value.count) 笔流水，包含全部分类与核算结果。")
                            ShareLink(item: value.url) { Label("分享完整文件", systemImage: "square.and.arrow.up") }
                                .accessibilityIdentifier("event-report-file-share")
                        }
                        .padding()
                        .navigationTitle("事件文件导出")
                        .terminalNativeChrome()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { view.export = nil } } }
                    }
                    .ledgerPrivacyProtectedSheet()
                }
                .sheet(item: view.$editing) { event in
                    LedgerEventEditor(event: event).ledgerPrivacyProtectedSheet()
                }
                .sheet(item: view.$adding) { origin in
                    LedgerDocumentAddSheet(origin: origin, base: view.draft(view.event), onAdded: { view.documentsReload += 1 })
                        .ledgerPrivacyProtectedSheet()
                }
                .alert("去掉名称和日期？", isPresented: view.$removing) {
                    Button("去掉", role: .destructive) { Task { await view.remove() } }
                        .accessibilityIdentifier("event-remove-confirm")
                    Button("取消", role: .cancel) { }
                } message: {
                    Text("只删除 events.bean 里的这一条，交易和它们的标签都会保留。")
                }
                .navigationDestination(isPresented: Binding(
                    get: { view.selectedTransaction != nil },
                    set: { if !$0 { view.selectedTransaction = nil } }
                )) {
                    if let transaction = view.selectedTransaction { TransactionDetailView(transaction: transaction) }
                }
                .navigationDestination(isPresented: Binding(
                    get: { view.selectedDocument != nil },
                    set: { if !$0 { view.selectedDocument = nil } }
                )) {
                    if let document = view.selectedDocument { LedgerDocumentDetailView(document: document) }
                }
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if session.isLocal {
                Menu {
                    Button("导出完整 Markdown 文件", action: prepareExport)
                        .disabled(exportID != nil || !scope.readable)
                    Button("图片与剪贴板导出") { sharePresented = true }
                } label: { symbol("square.and.arrow.up") }
                    .accessibilityLabel("导出")
                    .accessibilityIdentifier("event-report-export-menu")
                    .disabled(!aggregateCurrent)
            } else {
                Button { sharePresented = true } label: { symbol("square.and.arrow.up") }.accessibilityLabel("导出")
            }
            if session.canEditEvents {
                Menu {
                    Button("编辑事件", systemImage: "pencil") { editing = event }
                        .accessibilityIdentifier("event-report-edit")
                    if record != nil {
                        Button("去掉名称和日期", systemImage: "trash", role: .destructive) { removing = true }
                            .accessibilityIdentifier("event-report-remove")
                    }
                } label: { symbol("ellipsis") }
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("event-report-more")
                    .disabled(!aggregateCurrent)
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16)).frame(width: 44, height: 44).foregroundStyle(BalancedPalette.ink)
    }

    // MARK: Sections

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if let message = exportError { parts.append(.hosted(id: "export-error", key: message)) }
        if exportID != nil { parts.append(.hosted(id: "export-loading")) }
        if !session.isLocal || aggregateCurrent || (summary != nil && !session.privacyShielded && aggregateError == nil) {
            // The list already has the figures; the rest follows them.
            return parts + sections(event, complete: !session.isLocal || aggregateCurrent)
        }
        return parts + [aggregateError.map { LedgerUICardPart.hosted(id: "error", key: $0) } ?? .hosted(id: "loading")]
    }

    /// What the kit does not draw: the states of reading, and the attachments.
    @ViewBuilder private func hosted(_ id: String) -> some View {
        switch id {
        case "export-error":
            EventReportErrorPanel(title: String(localized: "完整事件文件生成失败"), detail: exportError ?? "", action: String(localized: "关闭")) { exportError = nil }
        case "export-loading": LedgerLoadingView(title: String(localized: "正在生成完整事件文件…"))
        case "error":
            EventReportErrorPanel(title: String(localized: "事件汇总读取失败"), detail: aggregateError ?? "", action: String(localized: "重试汇总")) { reload += 1 }
        case "diary-error":
            EventReportErrorPanel(title: String(localized: "事件流水读取失败"), detail: windowError ?? "", action: String(localized: "重试流水")) { reload += 1 }
        case "diary-loading": LedgerLoadingView(title: String(localized: "正在读取事件流水…"))
        case "documents":
            LedgerDocumentStrip(documents: relatedDocuments, draft: draft(event), open: { selectedDocument = $0 }, add: { adding = $0 })
                .environmentObject(session)
        default: LedgerLoadingView(title: String(localized: "正在核算完整事件…"))
        }
    }

    private func sections(_ event: LedgerEvent, complete: Bool) -> [LedgerUICardPart] {
        let shown = event.amounts.first { $0.currency == currency }?.currency ?? event.amounts.first?.currency
            ?? session.ledger?.valuationCurrency ?? "CNY"
        let parts = header(event, currency: shown) + split(event, currency: shown) + rhythm(event, currency: shown)
        return complete ? parts + details(event, currency: shown) : parts
    }

    /// What follows the figures once the whole event has been read.
    private func details(_ event: LedgerEvent, currency: String) -> [LedgerUICardPart] {
        var parts = categories(currency: currency)
        let related = relatedDocuments
        let draft = draft(event)
        if documents != nil, draft != nil || !related.isEmpty {
            parts.append(.hosted(id: "documents", key: "\(related)\(String(describing: draft))", gap: LedgerSpace.section))
        }
        parts.append(.content(id: "count", LedgerUIEventHeading(
            title: String(localized: "流水"), trailing: String(localized: "\(event.transactionCount) 笔"),
            insets: NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: LedgerSpace.medium, trailing: 0),
            spoken: String(localized: "\(event.transactionCount) 笔流水"), identifier: "event-report-count"), gap: LedgerSpace.section))
        return parts + diary(event, currency: currency, documents: related)
    }

    private func figure(_ net: Int, _ currency: String) -> LedgerUIEventMoney {
        LedgerUIEventMoney(net: net, currency: currency, visible: session.amountsVisible)
    }

    private func header(_ event: LedgerEvent, currency: String) -> [LedgerUICardPart] {
        let amount = event.amount(currency)
        var words: String?
        if amount.income != 0 {
            // Otherwise the parts below would not add up to the figure above.
            words = session.amountsVisible
                ? String(localized: "支出 \(money(amount.spend, currency)) · 收入 \(money(amount.income, currency))")
                : String(localized: "已减去收入")
        }
        var parts: [LedgerUICardPart] = [.content(id: "head", LedgerUIEventHead(
            name: event.name, detail: subtitle(event), total: figure(amount.net, currency), parts: words))]
        if event.amounts.count > 1 {
            parts.append(.content(id: "currencies", LedgerUIEventCurrencies(
                amounts: event.amounts.map { figure($0.net, $0.currency) }, chosen: currency, choose: LedgerUIFormAction { code in
                    self.currency = code
                    selectedColumn = nil
                }), gap: LedgerSpace.small))
        }
        return parts
    }

    private func subtitle(_ event: LedgerEvent) -> String {
        var parts: [String] = []
        if let start = event.start {
            parts.append(LedgerEventText.range(start, event.end))
            if event.isUpcoming(today: today) {
                parts.append(String(localized: "还有 \((LedgerEventDay.count(from: today, through: start) ?? 1) - 1) 天"))
            } else if event.isOngoing(today: today) {
                parts.append(String(localized: "进行中 · 第 \(event.elapsedDays(today: today)) 天"))
            } else {
                parts.append(String(localized: "\(event.length(today: today) ?? 1) 天"))
            }
        } else if let first = event.firstDate {
            parts.append(LedgerEventText.range(first, event.lastDate))
        }
        // A tag without a name is already the title.
        if event.name != event.tag { parts.append("#" + event.tag) }
        if event.start == nil { parts.append(event.kind.title) }
        return parts.joined(separator: " · ")
    }

    private func split(_ event: LedgerEvent, currency: String) -> [LedgerUICardPart] {
        guard event.start != nil, !event.days.isEmpty else { return [] }
        func part(_ phase: LedgerEvent.Phase, _ title: String, _ token: LedgerThemeToken) -> LedgerUIEventSplit.Part {
            LedgerUIEventSplit.Part(title: title, money: figure(event.spend(phase, currency: currency), currency), token: token)
        }
        var during = part(.during, LedgerEventText.during(event), .chartMuted)
        if let average = event.dailyAverage(currency, today: today) {
            during.title += " · " + String(localized: "日均 \(session.amountsVisible ? money(average, currency) : "••••••")")
            during.long = true
        }
        let sides = [part(.before, LedgerEventText.before(event), .ink), part(.after, LedgerEventText.after(event), .edge)]
        let parts = (sides[0].money.net != 0 ? [sides[0]] : []) + [during] + (sides[1].money.net != 0 ? [sides[1]] : [])
        return [.content(id: "split", LedgerUIEventSplit(parts: parts, large: dynamicTypeSize.isAccessibilitySize), gap: LedgerSpace.medium)]
    }

    private func rhythm(_ event: LedgerEvent, currency: String) -> [LedgerUICardPart] {
        let unit = rhythmUnit(event)
        let columns = rhythmColumns(event, unit: unit, currency: currency)
        guard columns.count > 1, columns.contains(where: { $0.spend > 0 }) else { return [] }
        let selected = columns.first { $0.id == selectedColumn } ?? columns.max { $0.spend < $1.spend }
        let when = selected.map { column in
            (column.start == column.end ? LedgerEventText.monthDay(column.start) + " " + LedgerEventText.weekday(column.start)
                : LedgerEventText.monthDay(column.start) + " – " + LedgerEventText.monthDay(column.end))
                + " · " + String(localized: "\(column.count) 笔")
        }
        // At most seven labels, evenly apart.
        let step = columns.count > 7 ? Int((Double(columns.count) / 6).rounded(.up)) : 1
        let drawn = columns.enumerated().map { index, column in
            LedgerUIEventRhythm.Column(id: column.id, money: figure(column.spend, currency),
                                       label: index % step == 0 ? axis(column, unit: unit) : nil, spoken: spoken(column, currency: currency))
        }
        return [
            .content(id: "rhythm-title", LedgerUIEventHeading(title: rhythmTitle(event, unit: unit), trailing: when), gap: LedgerSpace.section),
            .content(id: "rhythm", LedgerUIEventRhythm(columns: drawn, chosen: selected?.id, choose: LedgerUIFormAction { id in
                LedgerFeedback.selection()
                selectedColumn = id
            }), gap: LedgerSpace.small),
        ]
    }

    private func axis(_ column: LedgerEventRhythm.Column, unit: LedgerEventRhythm.Unit) -> String {
        unit == .month ? LedgerDateLabel.month(number: Int(column.start.dropFirst(5).prefix(2)) ?? 1) : LedgerEventText.short(column.start)
    }

    private func spoken(_ column: LedgerEventRhythm.Column, currency: String) -> String {
        let day = column.start == column.end ? LedgerEventText.monthDay(column.start) : LedgerEventText.range(column.start, column.end)
        return "\(day), \(figure(column.spend, currency).spoken), " + String(localized: "\(column.count) 笔")
    }

    private func rhythmUnit(_ event: LedgerEvent) -> LedgerEventRhythm.Unit {
        event.start == nil ? .month : LedgerEventRhythm.unit(days: event.elapsedDays(today: today))
    }

    private func rhythmColumns(_ event: LedgerEvent, unit: LedgerEventRhythm.Unit, currency: String) -> [LedgerEventRhythm.Column] {
        guard !event.days.isEmpty else { return [] }
        if let start = event.start {
            guard !event.isUpcoming(today: today), let end = event.lastShownDay(today: today) else { return [] }
            return LedgerEventRhythm.columns(event.days, from: start, through: end, unit: unit, currency: currency)
        }
        // A 长期标签 shows its last year.
        guard let first = event.firstDate, let last = event.lastDate else { return [] }
        return Array(LedgerEventRhythm.columns(event.days, from: first, through: last, unit: unit, currency: currency).suffix(12))
    }

    private func rhythmTitle(_ event: LedgerEvent, unit: LedgerEventRhythm.Unit) -> String {
        guard event.start != nil else { return String(localized: "每月支出") }
        switch unit {
        case .day: return event.isTrip ? String(localized: "途中每天") : String(localized: "期间每天")
        case .week: return event.isTrip ? String(localized: "途中每周") : String(localized: "期间每周")
        case .month: return event.isTrip ? String(localized: "途中每月") : String(localized: "期间每月")
        }
    }

    private func categories(currency: String) -> [LedgerUICardPart] {
        let all = session.isLocal ? aggregate?.categoryAmounts ?? []
            : EventTagCategoryAmount.of(report.transactions, labels: accountLabels)
        let shown = all.filter { $0.currency == currency }
        guard !shown.isEmpty else { return [] }
        let total = shown.reduce(0.0) { $0 + Double($1.amount) }, largest = Double(max(1, shown[0].amount))
        let heading = LedgerUICardPart.content(id: "categories", LedgerUIEventHeading(
            title: String(localized: "花在哪"), trailing: String(localized: "\(shown.count) 个分类")), gap: LedgerSpace.section)
        return [heading] + shown.map { category in
            LedgerUICardPart.content(id: "category-" + category.id, LedgerUIEventCategory(
                title: category.label,
                share: session.amountsVisible ? String(format: "%.1f%%", Double(category.amount) / total * 100) : "—",
                amount: LedgerUIEventFigure(minorUnits: category.amount, currency: currency, visible: session.amountsVisible),
                part: Double(category.amount) / largest), gap: LedgerSpace.medium)
        }
    }

    // MARK: Documents

    /// The documents with the event's tag, and those of a transaction on the page.
    private var relatedDocuments: [LedgerDocument] {
        guard let documents else { return [] }
        let sources = Set((windowCurrent ? window?.transactions ?? [] : []).map { "\($0.source.file):\($0.source.line)" })
        return documents.documents.filter { document in
            document.tags.contains(tag) || document.transactions.contains { sources.contains($0.id) }
        }
    }

    private func draft(_ event: LedgerEvent) -> LedgerDocumentDraft? {
        guard session.canEditEvents else { return nil }
        // A receipt found later still belongs to the event's last day.
        let date = min(today, event.end ?? today)
        return LedgerDocumentDraft(name: "", fileExtension: "", account: aggregate?.categoryAmounts.first?.account ?? "",
                                   date: date, tags: [tag])
    }

    // MARK: Diary

    private func diary(_ event: LedgerEvent, currency: String, documents: [LedgerDocument]) -> [LedgerUICardPart] {
        if session.isLocal, !windowCurrent {
            return [windowError.map { LedgerUICardPart.hosted(id: "diary-error", key: $0) } ?? .hosted(id: "diary-loading")]
        }
        let whole = !session.isLocal || (displayedPage == 0 && window?.isComplete != false)
        let groups = LedgerEventDiaryGroup.groups(event, transactions: report.transactions, documents: documents, isWhole: whole)
        var parts: [LedgerUICardPart] = []
        if groups.isEmpty {
            parts.append(.content(id: "diary-empty", LedgerUIFormWords(text: String(localized: "给交易加上 #\(tag) 标签，它们就会出现在这里。"), insets: .zero)))
        }
        let labels = accountLabels
        parts += groups.map { LedgerUICardPart.content(id: "day-" + $0.id, day($0, of: event, currency: currency, labels: labels)) }
        if !whole {
            parts.append(.content(id: "pager", LedgerUIEventPager(
                page: displayedPage + 1, hasLast: displayedPage > 0 && !windowLoading, hasNext: window?.isComplete == false && !windowLoading,
                turn: LedgerUIFormAction { step in
                    let target = max(0, displayedPage + step)
                    if page == target { reload += 1 } else { page = target }
                })))
        }
        return parts
    }

    private func day(_ group: LedgerEventDiaryGroup, of event: LedgerEvent, currency: String, labels: [String: String]) -> LedgerUIEventDay {
        let first = LedgerEventText.short(group.first), last = LedgerEventText.short(group.last)
        let title: String, detail: String
        var dated = false
        switch group.kind {
        case let .day(number):
            title = number.map { String(localized: "第 \($0) 天") } ?? LedgerEventText.monthDay(group.first)
            detail = number == nil ? String(LedgerEventDay.year(group.first)) : first + " " + LedgerEventText.weekday(group.first)
        case .before, .after:
            title = group.kind == .before ? LedgerEventText.before(event) : LedgerEventText.after(event)
            detail = first == last ? first : first + " – " + last
            dated = true
        }
        let spend = group.spend(event, currency: currency)
        return LedgerUIEventDay(
            title: title, detail: detail, spend: spend == 0 ? nil : figure(spend, currency),
            rows: group.transactions.map { row($0, currency: currency, labels: labels, dated: dated) },
            enabled: !(session.isLocal && windowLoading),
            documents: group.documents.map { document in
                LedgerUIDocumentRow(document, in: session, labels: labels, today: today, side: 0, large: dynamicTypeSize.isAccessibilitySize) {
                    selectedDocument = document
                }
            }, large: dynamicTypeSize.isAccessibilitySize)
    }

    /// `dated`: the row says its day, which the rail does not.
    private func row(_ transaction: LedgerTransaction, currency: String, labels: [String: String], dated: Bool) -> LedgerUIEventDay.Row {
        let presentation = TransactionPresentation(transaction: transaction)
        let income = presentation.kind == .income
        let category = transaction.postings.first { $0.account.hasPrefix("Expenses:") || $0.account.hasPrefix("Income:") }
        let funding = transaction.postings.first { $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:") }
        // "餐饮 · 现金"
        let names = [category, funding].compactMap { $0?.account }.map { labels[$0] ?? $0.split(separator: ":").last.map(String.init) ?? $0 }
        return LedgerUIEventDay.Row(
            id: transaction.id, title: presentation.title,
            detail: ((dated ? [LedgerEventText.short(transaction.date)] : []) + names).joined(separator: " · "),
            amount: LedgerUIEventFigure(minorUnits: presentation.minorUnits, currency: presentation.currency, prefix: income ? "+" : "",
                                        token: income ? .income : presentation.kind == .transfer ? .meta : .ink,
                                        showsCurrency: presentation.currency != currency, visible: session.amountsVisible),
            tap: LedgerUIFormAction { selectedTransaction = transaction })
    }

    private func money(_ minorUnits: Int, _ currency: String) -> String {
        MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false).replacingOccurrences(of: "-", with: "−")
    }

    // MARK: Loading

    private func loadAggregate() async {
        guard active, scope.readable else { return }
        let key = aggregateRequest
        aggregateError = nil
        do {
            // The dates come first: a guess on screen for a moment would then jump.
            let known = try? await session.events().records.first { $0.tag == tag }
            let result = try await session.localEventTagReport(tag)
            guard !Task.isCancelled, key == aggregateRequest, scope.readable else { return }
            record = known
            aggregate = result; aggregateScope = key.scope
        } catch {
            if !Task.isCancelled, key == aggregateRequest { aggregateError = error.localizedDescription }
        }
    }
    private func loadWindow() async {
        guard active, scope.readable else { return }
        let key = request
        windowLoading = true; windowError = nil
        defer { if key == request { windowLoading = false } }
        do {
            let result = try await session.localEventTagWindow(tag, index: key.page)
            guard !Task.isCancelled, key == request, scope.readable else { return }
            window = result; windowScope = key.scope; displayedPage = key.page
        } catch {
            if !Task.isCancelled, key == request { windowError = error.localizedDescription }
        }
    }
    private func remove() async {
        do {
            try await session.removeEvent(tag: tag)
        } catch {
            editError = error.localizedDescription
        }
    }
    private func cancelExport() {
        exportID = nil
        exportTask?.cancel(); exportTask = nil
        if let exportOwner { session.discardLocalEventReportExport(exportOwner) }
        exportOwner = nil; export = nil
    }
    private func prepareExport() {
        guard session.isLocal, scope.readable, exportID == nil else { return }
        cancelExport()
        let id = UUID(), captured = scope
        exportID = id; exportError = nil
        exportTask = Task { @MainActor in
            defer { if exportID == id { exportID = nil; exportTask = nil } }
            do {
                let result = try await session.prepareLocalEventReportExport(tag)
                guard !Task.isCancelled, exportID == id, captured == scope else {
                    session.discardLocalEventReportExport(result); return
                }
                exportOwner = result; export = result
            } catch {
                if !Task.isCancelled, exportID == id { exportError = error.localizedDescription }
            }
        }
    }
}
