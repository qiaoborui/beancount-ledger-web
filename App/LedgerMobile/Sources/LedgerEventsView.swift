import SwiftUI
import UIKit

/// 事件: a year of trips, moves and the like, standing where they were, and
/// under them the tags that run on. Pushed from 更多 and 收支分析; a sheet
/// wraps it in its own stack and passes `barless: false`.
struct EventTagListView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
        LedgerUICardFormPage(identifier: "events-list", margin: LedgerSpace.page, bottom: LedgerSpace.section, parts: parts,
                             bring: selection.map { "event-" + $0 }, host: { id in AnyView(hosted(id)) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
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
                if !searching { query = "" }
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

    // MARK: Content

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if searching { parts.append(.content(id: "search", LedgerUIEventSearch(text: query, change: LedgerUIFormAction { query = $0 }))) }
        if unreadableCount > 0 { parts.append(.hosted(id: "unreadable", key: "\(unreadableCount)")) }
        guard readable else { return parts }
        if session.isLocal, let error = session.localEventTagSummaryError { return parts + [.hosted(id: "error", key: error)] }
        if session.isLocal, session.localEventTagSummaries == nil { return parts + [.hosted(id: "loading")] }
        let catalog = catalog
        if catalog.isEmpty { return parts + emptyParts }
        return parts + (trimmedQuery.isEmpty ? content(catalog) : results(catalog))
    }

    /// What the kit does not draw: the states of reading the ledger.
    @ViewBuilder private func hosted(_ id: String) -> some View {
        switch id {
        case "unreadable":
            StatusBanner(message: String(localized: "有 \(unreadableCount) 个事件的写法无法识别，请在账本文件 events.bean 里检查。"),
                         style: .pending).padding(.top, 6)
        case "error":
            EventReportErrorPanel(title: String(localized: "标签汇总读取失败"), detail: session.localEventTagSummaryError ?? "",
                                  action: String(localized: "重试")) {
                Task { await session.loadLocalEventTagSummaries(force: true) }
            }
        default: LedgerLoadingView(title: String(localized: "正在统计全部标签…"))
        }
    }

    private func content(_ catalog: LedgerEventCatalog) -> [LedgerUICardPart] {
        let today = today
        let year = year ?? catalog.startingYear(today: today)
        let events = catalog.events(in: year)
        let totals = LedgerEventCatalog.totals(events, preferred: session.ledger?.valuationCurrency)
        let shown = totals.first { $0.currency == currency }?.currency ?? totals.first?.currency
            ?? session.ledger?.valuationCurrency ?? "CNY"
        let selected = events.contains { $0.id == selection } ? selection
            : events.max { $0.amount(shown).net < $1.amount(shown).net }?.id
        let years = catalog.years(today: today)
        var parts: [LedgerUICardPart] = [.content(id: "year", LedgerUIEventYear(
            title: String(localized: "\(String(year)) 年 · \(events.count) 个事件"),
            total: LedgerUIEventMoney(net: totals.first { $0.currency == shown }?.net ?? 0, currency: shown, visible: session.amountsVisible),
            hasLast: years.contains(year - 1), hasNext: years.contains(year + 1),
            turn: LedgerUIFormAction { step in
                LedgerFeedback.selection()
                self.year = year + step
                selection = nil
            }))]
        if totals.count > 1 {
            parts.append(.content(id: "currencies", LedgerUIEventCurrencies(
                amounts: totals.map(money), chosen: shown, choose: LedgerUIFormAction { currency = $0 })))
        }
        if events.isEmpty {
            let words = catalog.events.isEmpty ? String(localized: "还没有带日期的事件。打开一个标签，可以把它设成事件。") : String(localized: "这一年没有事件。")
            parts.append(.content(id: "none", LedgerUIFormWords(text: words, insets: NSDirectionalEdgeInsets(
                top: LedgerSpace.section, leading: 0, bottom: LedgerSpace.section, trailing: 0))))
        } else {
            parts.append(.content(id: "skyline", skyline(events, year: year, currency: shown, selected: selected)))
            parts += events.map { row($0, currency: shown, selected: $0.id == selected) }
        }
        if !catalog.tags.isEmpty {
            parts.append(.content(id: "tags", LedgerUIEventHeading(
                title: String(localized: "长期标签"), trailing: String(localized: "不按起止日期算"),
                insets: NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: 0, bottom: LedgerSpace.small, trailing: 0))))
            parts += catalog.tags.map { row($0, currency: nil, selected: false) }
        }
        return parts
    }

    private func money(_ amount: EventTagAmount) -> LedgerUIEventMoney {
        LedgerUIEventMoney(net: amount.net, currency: amount.currency, visible: session.amountsVisible)
    }

    private func skyline(_ events: [LedgerEvent], year: Int, currency: String, selected: String?) -> LedgerUIEventSkyline {
        LedgerUIEventSkyline(
            source: events,
            events: events.map { event in
                let amount = money(event.amount(currency))
                let when = event.start.map { LedgerEventText.range($0, event.end) } ?? ""
                return LedgerUIEventSkyline.Event(id: event.id, name: event.name, money: amount,
                                                  open: event.isOngoing(today: today) || event.isUpcoming(today: today),
                                                  spoken: "\(event.name), \(when), \(amount.spoken)")
            },
            year: year, currency: currency, today: today, chosen: selected, large: dynamicTypeSize.isAccessibilitySize,
            choose: LedgerUIFormAction { id in
                LedgerFeedback.selection()
                selection = id
            })
    }

    private func row(_ event: LedgerEvent, currency: String?, selected: Bool) -> LedgerUICardPart {
        var end: String?
        if let start = event.start {
            if event.isOngoing(today: today) {
                end = String(localized: "今天")
            } else if let last = event.end, last != start {
                end = LedgerEventText.short(last)
            }
        }
        // The page's currency first.
        let first = event.amounts.filter { $0.currency == currency }
        let amounts = first + event.amounts.filter { $0.currency != currency }
        return .content(id: "event-" + event.id, LedgerUIEventRow(
            id: event.tag, start: event.start.map(LedgerEventText.short), end: end, name: event.name,
            detail: LedgerEventText.detail(event, today: today), amounts: amounts.map(money), chosen: selected,
            large: dynamicTypeSize.isAccessibilitySize, tap: LedgerUIFormAction { openTag = event.tag }))
    }

    private func results(_ catalog: LedgerEventCatalog) -> [LedgerUICardPart] {
        let found = catalog.matching(trimmedQuery)
        guard found.isEmpty else { return found.map { row($0, currency: nil, selected: false) } }
        return [.content(id: "unfound", LedgerUIEmptyNote(symbol: "magnifyingglass", title: String(localized: "没有找到"),
                                                          detail: String(localized: "换个名称或标签试试。")))]
    }

    private var emptyParts: [LedgerUICardPart] {
        let note = LedgerUICardPart.content(id: "empty", LedgerUIEmptyNote(
            symbol: "flag", title: String(localized: "还没有事件"),
            detail: String(localized: "旅行、搬家、装修这类有始有终的事，给相关交易加上同一个标签，就能在这里单独核算。")))
        guard session.canEditEvents else { return [note] }
        return [note, .capsule(id: "events-empty-add", title: String(localized: "新建事件"), tap: LedgerUIFormAction { editing = true })]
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
