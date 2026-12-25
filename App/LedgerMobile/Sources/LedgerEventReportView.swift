import SwiftUI

/// One event settled on its own: what it cost before and during it, each day,
/// where the money went, its documents, and a diary of its days. A 长期标签
/// has the same page without a before and an average.
///
/// The figures are complete all-history aggregates. Only the diary is a page
/// of at most a hundred rows on a local ledger.
struct EventTagReportView: View {
    @EnvironmentObject private var session: LedgerSession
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let message = exportError {
                    EventReportErrorPanel(title: String(localized: "完整事件文件生成失败"), detail: message, action: String(localized: "关闭")) { exportError = nil }
                }
                if exportID != nil { LedgerLoadingView(title: String(localized: "正在生成完整事件文件…")) }
                if !session.isLocal || aggregateCurrent || (summary != nil && !session.privacyShielded && aggregateError == nil) {
                    // The list already has the figures; the rest follows them.
                    sections(event, complete: !session.isLocal || aggregateCurrent)
                } else if let aggregateError {
                    EventReportErrorPanel(title: String(localized: "事件汇总读取失败"), detail: aggregateError, action: String(localized: "重试汇总")) { reload += 1 }
                } else {
                    LedgerLoadingView(title: String(localized: "正在核算完整事件…"))
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
            .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .ledgerToast(pageToast)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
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

    @ViewBuilder private func sections(_ event: LedgerEvent, complete: Bool) -> some View {
        let shown = event.amounts.first { $0.currency == currency }?.currency ?? event.amounts.first?.currency
            ?? session.ledger?.valuationCurrency ?? "CNY"
        let related = relatedDocuments
        header(event, currency: shown)
        split(event, currency: shown)
        rhythm(event, currency: shown)
        if complete {
            categories(currency: shown)
            let draft = draft(event)
            if documents != nil, draft != nil || !related.isEmpty {
                LedgerDocumentStrip(documents: related, draft: draft, onChange: { documentsReload += 1 })
                    .padding(.top, LedgerSpace.section)
            }
            LedgerEventHeading(title: String(localized: "流水"), trailing: String(localized: "\(event.transactionCount) 笔"))
                .padding(.top, LedgerSpace.section)
                .padding(.bottom, LedgerSpace.medium)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(event.transactionCount) 笔流水"))
                .accessibilityIdentifier("event-report-count")
            diary(event, currency: shown, documents: related)
        }
    }

    private func header(_ event: LedgerEvent, currency: String) -> some View {
        let amount = event.amount(currency)
        return VStack(alignment: .leading, spacing: 0) {
            Text(event.name).balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle(event)).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            LedgerEventAmount(net: amount.net, currency: currency, size: LedgerType.hero, showsCurrency: true, currencyScale: 0.62)
                .padding(.top, LedgerSpace.medium)
            if amount.income != 0 {
                // Otherwise the parts below would not add up to the figure above.
                Text(session.amountsVisible
                    ? String(localized: "支出 \(money(amount.spend, currency)) · 收入 \(money(amount.income, currency))")
                    : String(localized: "已减去收入"))
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            LedgerEventCurrencyPicker(amounts: event.amounts, selection: currency) { self.currency = $0; selectedColumn = nil }
                .padding(.top, LedgerSpace.small)
        }
        .padding(.top, LedgerSpace.small)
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

    @ViewBuilder private func split(_ event: LedgerEvent, currency: String) -> some View {
        if event.start != nil, !event.days.isEmpty {
            let before = event.spend(.before, currency: currency), during = event.spend(.during, currency: currency)
            let after = event.spend(.after, currency: currency)
            let average = event.dailyAverage(currency, today: today)
            let parts = [
                Part(id: "before", title: LedgerEventText.before(event), amount: before, color: BalancedPalette.ink),
                Part(id: "during", title: LedgerEventText.during(event), amount: during, color: BalancedPalette.chartMuted, average: average),
                Part(id: "after", title: LedgerEventText.after(event), amount: after, color: BalancedPalette.edge),
            ].filter { $0.amount != 0 || $0.id == "during" }
            VStack(spacing: LedgerSpace.small) {
                if parts.filter({ $0.amount > 0 }).count > 1 { bar(parts.filter { $0.amount > 0 }) }
                PartsLayout(parts: parts) { part in legend(part, currency: currency, showsDot: parts.count > 1) }
            }
            .padding(.top, LedgerSpace.medium)
        }
    }

    private struct Part: Identifiable {
        let id: String
        let title: String
        let amount: Int
        let color: Color
        var average: Int?
    }

    /// The parts beside each other, the last at the trailing edge; under each
    /// other at the largest text sizes.
    private struct PartsLayout<Legend: View>: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        let parts: [Part]
        @ViewBuilder let legend: (Part) -> Legend

        var body: some View {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LedgerSpace.small) { ForEach(parts) { legend($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: LedgerSpace.small) {
                    ForEach(parts) { part in
                        if part.id != parts.first?.id { Spacer(minLength: 0) }
                        legend(part)
                    }
                    if parts.count == 1 { Spacer(minLength: 0) }
                }
            }
        }
    }

    private func bar(_ parts: [Part]) -> some View {
        let total = parts.reduce(0.0) { $0 + Double($1.amount) }
        return GeometryReader { proxy in
            HStack(spacing: 3) {
                ForEach(parts) { part in
                    Capsule().fill(part.color)
                        .frame(width: max(6, (proxy.size.width - 3 * CGFloat(parts.count - 1)) * CGFloat(Double(part.amount) / total)))
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
            .clipped()
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func legend(_ part: Part, currency: String, showsDot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if showsDot { Circle().fill(part.color).frame(width: 7, height: 7).accessibilityHidden(true) }
                Text(part.average.map { part.title + " · " + String(localized: "日均 \(session.amountsVisible ? money($0, currency) : "••••••")") } ?? part.title)
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            // Alone, it is the figure at the top.
            if showsDot { LedgerEventAmount(net: part.amount, currency: currency) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func rhythm(_ event: LedgerEvent, currency: String) -> some View {
        let unit = rhythmUnit(event)
        let columns = rhythmColumns(event, unit: unit, currency: currency)
        if columns.count > 1, columns.contains(where: { $0.spend > 0 }) {
            let selected = columns.first { $0.id == selectedColumn } ?? columns.max { $0.spend < $1.spend }
            VStack(alignment: .leading, spacing: LedgerSpace.small) {
                LedgerEventHeading(title: rhythmTitle(event, unit: unit), trailing: selected.map { column in
                    (column.start == column.end ? LedgerEventText.monthDay(column.start) + " " + LedgerEventText.weekday(column.start)
                        : LedgerEventText.monthDay(column.start) + " – " + LedgerEventText.monthDay(column.end))
                        + " · " + String(localized: "\(column.count) 笔")
                })
                LedgerEventRhythmChart(columns: columns, unit: unit, currency: currency, selection: selected?.id) { id in
                    LedgerFeedback.selection()
                    withLedgerAnimation(.easeOut(duration: 0.15)) { selectedColumn = id }
                }
            }
            .padding(.top, LedgerSpace.section)
        }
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

    @ViewBuilder private func categories(currency: String) -> some View {
        let all = session.isLocal ? aggregate?.categoryAmounts ?? []
            : EventTagCategoryAmount.of(report.transactions, labels: accountLabels)
        let shown = all.filter { $0.currency == currency }
        if !shown.isEmpty {
            let total = shown.reduce(0.0) { $0 + Double($1.amount) }, largest = Double(max(1, shown[0].amount))
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                LedgerEventHeading(title: String(localized: "花在哪"), trailing: String(localized: "\(shown.count) 个分类"))
                ForEach(shown) { category in
                    VStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.small) {
                            Text(category.label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: session.amountsVisible ? String(format: "%.1f%%", Double(category.amount) / total * 100) : "—")
                                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                            BalancedAmount(minorUnits: category.amount, currency: currency)
                        }
                        GeometryReader { proxy in
                            Capsule().fill(BalancedPalette.rule)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(BalancedPalette.ink)
                                        .frame(width: max(4, proxy.size.width * CGFloat(Double(category.amount) / largest)))
                                }
                        }
                        .frame(height: 4)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, LedgerSpace.section)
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

    @ViewBuilder private func diary(_ event: LedgerEvent, currency: String, documents: [LedgerDocument]) -> some View {
        if session.isLocal, !windowCurrent {
            if let windowError {
                EventReportErrorPanel(title: String(localized: "事件流水读取失败"), detail: windowError, action: String(localized: "重试流水")) { reload += 1 }
            } else {
                LedgerLoadingView(title: String(localized: "正在读取事件流水…"))
            }
        } else {
            let whole = !session.isLocal || (displayedPage == 0 && window?.isComplete != false)
            let groups = LedgerEventDiaryGroup.groups(event, transactions: report.transactions, documents: documents, isWhole: whole)
            if groups.isEmpty {
                Text("给交易加上 #\(tag) 标签，它们就会出现在这里。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            let labels = accountLabels
            ForEach(groups) { group in
                LedgerEventDiarySection(event: event, group: group, currency: currency, accountLabels: labels,
                                        disabled: session.isLocal && windowLoading) { selectedTransaction = $0 }
                    .padding(.bottom, LedgerSpace.page)
            }
            if !whole { paginationControls }
        }
    }

    private var paginationControls: some View {
        HStack {
            Button("上一页") {
                let target = max(0, displayedPage - 1)
                if page == target { reload += 1 } else { page = target }
            }.disabled(displayedPage == 0 || windowLoading)
            Spacer()
            Text("第 \(displayedPage + 1) 页").foregroundStyle(BalancedPalette.meta)
                .accessibilityIdentifier("event-report-page")
            Spacer()
            Button("下一页") {
                let target = displayedPage + 1
                if page == target { reload += 1 } else { page = target }
            }.disabled(window?.isComplete != false || windowLoading)
        }
        .balancedFont(size: LedgerType.note)
        .frame(minHeight: 44)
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

/// One day of the diary: its number and date beside a rail, then what it
/// cost, its transactions and its documents.
private struct LedgerEventDiarySection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var leadWidth: CGFloat = 56
    let event: LedgerEvent
    let group: LedgerEventDiaryGroup
    let currency: String
    let accountLabels: [String: String]
    let disabled: Bool
    let open: (LedgerTransaction) -> Void

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: LedgerSpace.small) { lead; content }
        } else {
            HStack(alignment: .top, spacing: 0) {
                lead.frame(width: leadWidth, alignment: .leading)
                content
                    .padding(.leading, LedgerSpace.card)
                    .overlay(alignment: .leading) { BalancedPalette.rule.frame(width: 1) }
                    .padding(.leading, LedgerSpace.medium)
            }
        }
    }

    private var lead: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
            if let subtitle { Text(subtitle).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta) }
        }
        .monospacedDigit()
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var title: String {
        switch group.kind {
        case .before: LedgerEventText.before(event)
        case .after: LedgerEventText.after(event)
        case let .day(number?): String(localized: "第 \(number) 天")
        case .day: LedgerEventText.monthDay(group.first)
        }
    }

    private var subtitle: String? {
        switch group.kind {
        case .day(number: nil): return String(LedgerEventDay.year(group.first))
        case .day: return LedgerEventText.short(group.first) + " " + LedgerEventText.weekday(group.first)
        case .before, .after:
            let first = LedgerEventText.short(group.first), last = LedgerEventText.short(group.last)
            return first == last ? first : first + " – " + last
        }
    }

    private var isDay: Bool { if case .day = group.kind { true } else { false } }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            let spend = group.spend(event, currency: currency)
            if spend != 0 {
                LedgerEventAmount(net: spend, currency: currency, size: LedgerType.note, color: BalancedPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.bottom, 2)
            }
            ForEach(group.transactions) { transaction in
                Button { open(transaction) } label: { row(transaction) }
                    .buttonStyle(LedgerCardPressStyle())
                    .disabled(disabled)
                    .accessibilityIdentifier("event-report-row-" + transaction.id)
            }
            if !group.documents.isEmpty {
                VStack(spacing: 6) { ForEach(group.documents) { LedgerDocumentRow(document: $0) } }
                    .padding(.top, LedgerSpace.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ transaction: LedgerTransaction) -> some View {
        let presentation = TransactionPresentation(transaction: transaction)
        let large = dynamicTypeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(detail(transaction)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            .lineLimit(large ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            BalancedAmount(minorUnits: presentation.minorUnits, currency: presentation.currency,
                           color: presentation.kind == .income ? BalancedPalette.income
                               : presentation.kind == .transfer ? BalancedPalette.meta : BalancedPalette.ink,
                           prefix: presentation.kind == .income ? "+" : "", showsCurrency: presentation.currency != currency)
                .layoutPriority(1)
        }
        .padding(.vertical, 9)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "餐饮 · 现金"; a booking also says its day, which the rail does not.
    private func detail(_ transaction: LedgerTransaction) -> String {
        let category = transaction.postings.first { $0.account.hasPrefix("Expenses:") || $0.account.hasPrefix("Income:") }
        let funding = transaction.postings.first { $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:") }
        let names = [category, funding].compactMap { $0?.account }.map { accountLabels[$0] ?? $0.split(separator: ":").last.map(String.init) ?? $0 }
        return ((isDay ? [] : [LedgerEventText.short(transaction.date)]) + names).joined(separator: " · ")
    }
}
