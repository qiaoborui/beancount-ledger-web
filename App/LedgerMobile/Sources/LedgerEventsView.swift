import SwiftUI

/// 事件: a year of trips, moves and the like, standing where they were, and
/// under them the tags that run on. Pushed from 更多 and 收支分析; a sheet
/// wraps it in its own stack and passes `barless: false`.
struct EventTagListView: View {
    @EnvironmentObject private var session: LedgerSession
    /// The page under it hides the system bar, so this one draws the app's.
    var barless = true

    @State private var records: [LedgerEventRecord] = []
    @State private var unreadableCount = 0
    @State private var year: Int?
    @State private var currency: String?
    @State private var selection: String?
    @State private var searching = false
    @State private var query = ""
    @State private var editing = false
    @State private var openTag: String?
    @FocusState private var searchFocused: Bool

    private var today: String { LedgerDateRange.today(now: session.now) }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.isRangeLoading)/\(session.isValuationCurrencyLoading)/\(session.transactionMutationStates.values.contains(.pending))"
    }

    private var catalog: LedgerEventCatalog {
        let summaries = session.isLocal
            ? session.localEventTagSummaries ?? []
            : EventTagCalculator.summarizeAllTags(from: session.visibleTransactions,
                accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
        return LedgerEventCatalog(summaries: summaries, records: session.isLocal ? session.localEvents?.records ?? records : records, preferredCurrency: session.ledger?.valuationCurrency)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if searching { searchField }
                    if unreadableCount > 0 {
                        StatusBanner(message: String(localized: "有 \(unreadableCount) 个事件的写法无法识别，请在账本文件 events.bean 里检查。"),
                                     style: .pending).padding(.top, 6)
                    }
                    if !readable {
                        EmptyView()
                    } else if session.isLocal, let error = session.localEventTagSummaryError {
                        EventReportErrorPanel(title: String(localized: "标签汇总读取失败"), detail: error, action: String(localized: "重试")) {
                            Task { await session.loadLocalEventTagSummaries(force: true) }
                        }
                    } else if session.isLocal && session.localEventTagSummaries == nil {
                        LedgerLoadingView(title: String(localized: "正在统计全部标签…"))
                    } else {
                        let catalog = catalog
                        if catalog.isEmpty { emptyState } else if !trimmedQuery.isEmpty { results(catalog) } else { content(catalog, proxy) }
                    }
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.bottom, LedgerSpace.section)
                .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("events-list")
        .ledgerSubpageChrome(String(localized: "事件"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, barless)
        .task(id: readKey) { await load() }
        .sheet(isPresented: $editing) {
            LedgerEventEditor(event: nil) { openTag = $0 }.ledgerPrivacyProtectedSheet()
        }
        .navigationDestination(item: $openTag) { EventTagReportView(tag: $0, barless: barless) }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var actions: some View {
        HStack(spacing: 0) {
            Button {
                withLedgerAnimation(.easeOut(duration: 0.2)) { searching.toggle() }
                if searching { searchFocused = true } else { query = "" }
            } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .accessibilityLabel(searching ? "结束搜索" : "搜索事件和标签")
            .accessibilityIdentifier("events-search")
            if session.isLocal {
                Button { editing = true } label: {
                    Image(systemName: "plus").font(.system(size: 16)).frame(width: 44, height: 44)
                        .foregroundStyle(BalancedPalette.ink)
                }
                .disabled(!session.canEditEvents)
                .accessibilityLabel("新建事件")
                .accessibilityIdentifier("events-add")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: LedgerSpace.small) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField("搜索事件和标签", text: $query)
                .balancedFont(size: LedgerType.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .accessibilityIdentifier("events-search-field")
        }
        .padding(.horizontal, LedgerSpace.card)
        .frame(minHeight: 44)
        .background(BalancedPalette.sunken, in: Capsule())
        .padding(.bottom, LedgerSpace.medium)
    }

    // MARK: Content

    @ViewBuilder private func content(_ catalog: LedgerEventCatalog, _ proxy: ScrollViewProxy) -> some View {
        let today = today
        let year = year ?? catalog.startingYear(today: today)
        let events = catalog.events(in: year)
        let totals = LedgerEventCatalog.totals(events, preferred: session.ledger?.valuationCurrency)
        let shown = totals.first { $0.currency == currency }?.currency ?? totals.first?.currency
            ?? session.ledger?.valuationCurrency ?? "CNY"
        let selected = events.contains { $0.id == selection } ? selection
            : events.max { $0.amount(shown).net < $1.amount(shown).net }?.id
        header(year: year, count: events.count, years: catalog.years(today: today), total: totals.first { $0.currency == shown }?.net ?? 0,
               currency: shown)
        LedgerEventCurrencyPicker(amounts: totals, selection: shown) { currency = $0 }
        if events.isEmpty {
            Text(catalog.events.isEmpty ? "还没有带日期的事件。打开一个标签，可以把它设成事件。" : "这一年没有事件。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .padding(.vertical, LedgerSpace.section)
        } else {
            LedgerEventSkylineChart(events: events, year: year, currency: shown, today: today, selection: selected) { id in
                LedgerFeedback.selection()
                withLedgerAnimation(.easeOut(duration: 0.2)) {
                    selection = id
                    proxy.scrollTo(id)
                }
            }
            .padding(.top, LedgerSpace.small)
            .padding(.bottom, LedgerSpace.medium)
            LazyVStack(spacing: 0) {
                ForEach(events) { event in
                    row(event, currency: shown, selected: event.id == selected).id(event.id)
                }
            }
        }
        if !catalog.tags.isEmpty {
            LedgerEventHeading(title: String(localized: "长期标签"), trailing: String(localized: "不按起止日期算"))
                .padding(.top, LedgerSpace.section)
                .padding(.bottom, LedgerSpace.small)
            LazyVStack(spacing: 0) {
                ForEach(catalog.tags) { row($0, currency: nil, selected: false) }
            }
        }
    }

    private func header(year: Int, count: Int, years: ClosedRange<Int>, total: Int, currency: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(String(year)) 年 · \(count) 个事件").balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
                LedgerEventAmount(net: total, currency: currency, size: LedgerType.hero, showsCurrency: true, currencyScale: 0.62)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: LedgerSpace.small)
            HStack(spacing: 0) {
                turn(to: year - 1, "chevron.left", label: String(localized: "上一年"), in: years)
                turn(to: year + 1, "chevron.right", label: String(localized: "下一年"), in: years)
            }
            .overlay(Capsule().stroke(BalancedPalette.rule, lineWidth: 1).frame(height: 36))
        }
        .padding(.top, LedgerSpace.medium)
    }

    private func turn(to target: Int, _ symbol: String, label: String, in years: ClosedRange<Int>) -> some View {
        Button {
            LedgerFeedback.selection()
            year = target
            selection = nil
        } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(years.contains(target) ? BalancedPalette.ink : BalancedPalette.edge)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!years.contains(target))
        .accessibilityLabel(label)
    }

    private func row(_ event: LedgerEvent, currency: String?, selected: Bool) -> some View {
        Button { openTag = event.tag } label: {
            LedgerEventRow(event: event, currency: currency, today: today)
                .padding(.horizontal, LedgerSpace.medium)
                .background(selected ? BalancedPalette.sunken : .clear, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(LedgerCardPressStyle())
        // The fill reaches past the page's margin; the text stays on it.
        .padding(.horizontal, -LedgerSpace.medium)
        .accessibilityIdentifier("event-tag-summary-" + event.tag)
    }

    @ViewBuilder private func results(_ catalog: LedgerEventCatalog) -> some View {
        let found = catalog.matching(trimmedQuery)
        if found.isEmpty {
            BalancedEmptyState(glyph: "magnifyingglass", title: String(localized: "没有找到"),
                               detail: String(localized: "换个名称或标签试试。"))
        } else {
            LazyVStack(spacing: 0) {
                ForEach(found) { row($0, currency: nil, selected: false) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            BalancedEmptyState(glyph: "flag", title: String(localized: "还没有事件"),
                detail: String(localized: "旅行、搬家、装修这类有始有终的事，给相关交易加上同一个标签，就能在这里单独核算。"))
            if session.canEditEvents {
                Button { editing = true } label: {
                    Text("新建事件").balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.onFill)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(BalancedPalette.fill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("events-empty-add")
            }
        }
    }

    private func load() async {
        guard readable else { return }
        guard session.isLocal else { return }
        async let summaries: Void = session.loadLocalEventTagSummaries()
        do {
            let snapshot = try await session.events()
            if !Task.isCancelled { records = snapshot.records; unreadableCount = snapshot.unreadableCount }
        } catch { /* The tags are listed without their names. */ }
        await summaries
    }
}

/// The list on its own over another page.
struct EventTagListSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EventTagListView(barless: false)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } } }
        }
    }
}

/// One event or tag: when, its name, how long and how many, what it cost.
struct LedgerEventRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var dateWidth: CGFloat = 44
    let event: LedgerEvent
    /// The one the page draws; nil lists each.
    let currency: String?
    let today: String

    var body: some View {
        let large = dynamicTypeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
        layout {
            lead.frame(width: large ? nil : dateWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.name).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    .lineLimit(large ? nil : 1)
                Text(LedgerEventText.detail(event, today: today)).balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta).lineLimit(large ? nil : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                let amounts = ordered
                ForEach(amounts) { amount in
                    let first = amount.id == amounts.first?.id
                    LedgerEventAmount(net: amount.net, currency: amount.currency, size: first ? LedgerType.body : LedgerType.note,
                                      color: first ? BalancedPalette.ink : BalancedPalette.meta, showsCurrency: amounts.count > 1)
                }
                if amounts.isEmpty { Text(verbatim: "—").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta) }
            }
            .layoutPriority(1)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
    }

    /// The page's currency first.
    private var ordered: [EventTagAmount] {
        guard let currency, let first = event.amounts.first(where: { $0.currency == currency }) else { return event.amounts }
        return [first] + event.amounts.filter { $0.currency != currency }
    }

    @ViewBuilder private var lead: some View {
        if let start = event.start {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: LedgerEventText.short(start)).balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                if event.isOngoing(today: today) {
                    Text("今天").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                } else if let end = event.end, end != start {
                    Text(verbatim: LedgerEventText.short(end)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        } else {
            Text(verbatim: "#").balancedFont(size: LedgerType.title).foregroundStyle(BalancedPalette.meta).accessibilityHidden(true)
        }
    }
}
