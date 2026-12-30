import SwiftUI

private struct LedgerTimeRangeSheetPresenter: ViewModifier {
    @EnvironmentObject private var session: LedgerSession

    private var sheetBinding: Binding<Bool> {
        Binding(
            get: { session.rangePickerPresented },
            set: { presented in
                if presented { session.presentRangePicker() }
                else { session.dismissRangePicker() }
            }
        )
    }

    func body(content: Content) -> some View {
        content.sheet(isPresented: sheetBinding) {
            LedgerTimeRangeSheet()
                .ledgerPrivacyProtectedSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

extension View {
    func ledgerTimeRangeSheet() -> some View {
        modifier(LedgerTimeRangeSheetPresenter())
    }
}

/// Expense per month and day of one calendar year, for the sheet's grid,
/// rows and calendar dots. Display-only: no FX conversion, like the list.
private struct LedgerYearExpense: Equatable {
    var months = Array(repeating: 0, count: 12)
    var counts = Array(repeating: 0, count: 12)
    var days: Set<String> = []

    init(_ days: [String: LedgerDayExpense]) {
        for (date, value) in days {
            guard date.count >= 7, let month = Int(date.dropFirst(5).prefix(2)), (1...12).contains(month) else { continue }
            months[month - 1] &+= value.expense
            counts[month - 1] &+= value.count
            if value.expense > 0 { self.days.insert(date) }
        }
    }

    var total: Int { months.reduce(0, &+) }
    var count: Int { counts.reduce(0, &+) }
    func quarter(_ q: Int) -> Int { months[(q - 1) * 3..<q * 3].reduce(0, &+) }
    func quarterCount(_ q: Int) -> Int { counts[(q - 1) * 3..<q * 3].reduce(0, &+) }
}

private enum LedgerRangeMode: String, CaseIterable, Identifiable {
    case month, quarter, year, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .month: String(localized: "月")
        case .quarter: String(localized: "季")
        case .year: String(localized: "年")
        case .custom: String(localized: "自定义")
        }
    }

    init(_ preset: LedgerDateRangePreset) {
        switch preset {
        case .month: self = .month
        case .quarter: self = .quarter
        case .year: self = .year
        case .custom: self = .custom
        }
    }
}

/// The custom mode's one-tap ranges, each ending today.
private enum LedgerRangeShortcut: CaseIterable, Identifiable {
    case days7, days30, days90, yearToDate, lastMonth
    var id: Self { self }

    var title: String {
        switch self {
        case .days7: String(localized: "近 7 天")
        case .days30: String(localized: "近 30 天")
        case .days90: String(localized: "近 90 天")
        case .yearToDate: String(localized: "今年至今")
        case .lastMonth: String(localized: "上月")
        }
    }

    var identifier: String {
        switch self {
        case .days7: "7d"
        case .days30: "30d"
        case .days90: "90d"
        case .yearToDate: "ytd"
        case .lastMonth: "last-month"
        }
    }

    func range(now: Date) -> LedgerDateRange {
        let calendar = LedgerDateRange.calendar
        switch self {
        case .days7, .days30, .days90:
            let days = self == .days7 ? 7 : self == .days30 ? 30 : 90
            let start = calendar.date(byAdding: .day, value: -(days - 1), to: now) ?? now
            return .custom(start: start, end: now)
        case .yearToDate:
            let start = calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: 1, day: 1)) ?? now
            return .custom(start: start, end: now)
        case .lastMonth:
            let previous = calendar.date(byAdding: .month, value: -1, to: now) ?? now
            let parts = calendar.dateComponents([.year, .month], from: previous)
            let month = LedgerDateRange.month(year: parts.year ?? 2000, month: parts.month ?? 1)
            return LedgerDateRange(start: month.start, end: month.end, preset: .custom)
        }
    }
}

private struct LedgerTimeRangeSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var browsingYear: Int?
    /// Custom mode: the start a first tap picked, waiting for the end.
    @State private var pendingStart: Date?
    @State private var years: [Int: LedgerYearExpense] = [:]

    private var calendar: Calendar { LedgerDateRange.calendar }
    private var now: Date { session.now }
    private var draft: LedgerDateRange { session.draftRange }
    private var mode: LedgerRangeMode { LedgerRangeMode(draft.preset) }
    private var currentYear: Int { calendar.component(.year, from: now) }
    private var currentMonth: Int { calendar.component(.month, from: now) }
    private var currency: String { session.ledger?.summary.currency ?? "CNY" }

    private var draftYear: Int { calendar.component(.year, from: draft.endDate) }
    private var year: Int { browsingYear ?? draftYear }

    /// From the year the ledger's first account opens to this year, newest first.
    private var ledgerYears: [Int] {
        let opened = (session.ledger?.accounts ?? []).compactMap { LedgerDateRange.parse($0.openDate) }.min()
        let first = opened.map { calendar.component(.year, from: $0) } ?? currentYear - 4
        let lower = min(max(first, currentYear - 30), draftYear, currentYear)
        let upper = max(currentYear, draftYear)
        return Array((lower...upper).reversed())
    }

    private var dayCount: Int { draft.dayCount }

    var body: some View {
        NavigationStack {
            LedgerUIRangePage(range: range, act: act)
                .tint(BalancedPalette.fill)
                .navigationTitle("时间范围")
                .terminalNativeChrome()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { session.dismissRangePicker() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("回到本月") {
                            LedgerFeedback.selection()
                            pendingStart = nil
                            browsingYear = nil
                            session.selectDraftPreset(.month)
                        }
                        .foregroundStyle(BalancedPalette.secondary)
                        .accessibilityIdentifier("time-range-reset")
                    }
                }
        }
        .tint(BalancedPalette.fill)
        .task(id: wantedYears) { await loadYears(wantedYears) }
    }

    // MARK: - What the page shows

    private var range: LedgerUIRange {
        let custom = mode == .custom
        return LedgerUIRange(
            title: heroTitle, meta: heroMeta, steps: pendingStart == nil,
            modes: LedgerRangeMode.allCases.map { .init(id: $0.rawValue, title: $0.title) }, mode: LedgerRangeMode.allCases.firstIndex(of: mode) ?? 0,
            choices: choices, note: custom ? String(localized: "草稿，按下前页面不变") : nil, count: custom ? String(localized: "\(dayCount) 天") : nil,
            apply: String(localized: "查看 \(applyTitle)"))
    }

    private var choices: LedgerUIRange.Choices {
        switch mode {
        case .month: .months(yearStrip, months, sum: years[year].map { String(localized: "全年 \(figure($0.total))") },
                             note: String(localized: "格内为当月支出 · \(currency)"))
        case .quarter: .periods(yearStrip, quarters)
        case .year: .periods(nil, yearRows)
        case .custom: .days(days)
        }
    }

    private func act(_ action: LedgerUIRange.Action) {
        switch action {
        case let .step(by):
            LedgerFeedback.light()
            browsingYear = nil
            session.moveDraftRange(by: by)
        case let .mode(index): select(LedgerRangeMode.allCases[index])
        case let .year(year):
            LedgerFeedback.selection()
            browsingYear = year
        case let .month(month):
            LedgerFeedback.selection()
            session.setDraftRange(.month(year: year, month: month))
        case let .period(index):
            LedgerFeedback.selection()
            session.setDraftRange(mode == .quarter ? .quarter(year: year, quarter: index + 1) : .year(year: ledgerYears[index]))
        case let .shortcut(index):
            LedgerFeedback.selection()
            pendingStart = nil
            session.setDraftRange(LedgerRangeShortcut.allCases[index].range(now: now))
        case let .day(date): pick(date)
        case .apply:
            LedgerFeedback.selection()
            Task { await session.applyDraftRange() }
        }
    }

    private var heroTitle: String {
        if let pendingStart { return String(localized: "\(LedgerDateLabel.monthDay(pendingStart))起") }
        guard draft.preset == .custom else { return draft.displayTitle }
        if let shortcut = LedgerRangeShortcut.allCases.first(where: { $0.range(now: now) == draft }) {
            return shortcut.title
        }
        if draft.start == draft.end { return LedgerDateLabel.yearMonthDay(draft.startDate) }
        return "\(LedgerDateLabel.monthDay(draft.startDate)) – \(LedgerDateLabel.monthDay(draft.endDate))"
    }

    private var heroMeta: String {
        if pendingStart != nil { return String(localized: "再选一天作为结束") }
        return String(localized: "\(spanText) · \(dayCount) 天")
    }

    /// "08-01 → 08-31" within this year, full dates otherwise.
    private var spanText: String {
        let sameYear = draft.start.prefix(4) == draft.end.prefix(4) && Int(draft.start.prefix(4)) == currentYear
        let start = sameYear ? String(draft.start.dropFirst(5)) : draft.start
        let end = sameYear || draft.start.prefix(4) == draft.end.prefix(4) ? String(draft.end.dropFirst(5)) : draft.end
        return "\(start) → \(end)"
    }

    // MARK: - Modes

    /// A mode keeps the period the draft is in: 8月 → 季 is Q3 of the same year.
    private func select(_ item: LedgerRangeMode) {
        guard item != mode else { return }
        LedgerFeedback.selection()
        pendingStart = nil
        browsingYear = nil
        let anchor = min(draft.endDate, max(draft.startDate, now))
        let parts = calendar.dateComponents([.year, .month], from: anchor)
        let year = parts.year ?? currentYear
        let month = parts.month ?? 1
        switch item {
        case .month: session.setDraftRange(.month(year: year, month: month))
        case .quarter: session.setDraftRange(.quarter(year: year, quarter: (month - 1) / 3 + 1))
        case .year: session.setDraftRange(.year(year: year))
        case .custom: session.setDraftRange(LedgerDateRange(start: draft.start, end: draft.end, preset: .custom))
        }
    }

    private var yearStrip: LedgerUIRange.Years { .init(all: ledgerYears.reversed(), chosen: year, current: currentYear) }

    // MARK: - Month

    private var months: [LedgerUIRange.Month] {
        let stats = years[year]
        let peak = max(1, stats?.months.max() ?? 1)
        return (1...12).map { month in
            let future = year > currentYear || (year == currentYear && month > currentMonth)
            let amount = future ? nil : stats?.months[month - 1]
            return .init(
                title: LedgerDateLabel.month(number: month), spoken: monthAccessibilityLabel(month, amount: amount),
                amount: amount.map { figure($0, compact: true) }, ratio: Double(amount ?? 0) / Double(peak),
                chosen: draft.preset == .month && draftYear == year && calendar.component(.month, from: draft.startDate) == month,
                future: future, current: year == currentYear && month == currentMonth)
        }
    }

    private func monthAccessibilityLabel(_ month: Int, amount: Int?) -> String {
        let name = LedgerDateRange.month(year: year, month: month).displayTitle
        guard let amount, session.amountsVisible else { return name }
        return String(localized: "\(name)，支出 \(MoneyText.format(minorUnits: amount, currency: currency))")
    }

    // MARK: - Quarter and year rows

    private var quarters: [LedgerUIRange.Period] {
        let stats = years[year]
        let peak = max(1, (1...4).map { stats?.quarter($0) ?? 0 }.max() ?? 1)
        return (1...4).map { q in
            let range = LedgerDateRange.quarter(year: year, quarter: q)
            let future = range.startDate > now
            let running = !future && range.endDate >= calendar.startOfDay(for: now)
            let months = String(localized: "\((q - 1) * 3 + 1) 月 – \(q * 3) 月")
            return .init(
                id: "time-range-quarter-\(q)", title: String(localized: "第 \(q) 季度"), badge: running ? String(localized: "进行中") : nil,
                note: stats.map { String(localized: "\(months) · \($0.quarterCount(q)) 笔") } ?? months,
                amount: future ? nil : stats.map { figure($0.quarter(q), compact: true) },
                ratio: Double(stats?.quarter(q) ?? 0) / Double(peak), chosen: draft == range, enabled: !future)
        }
    }

    private var yearRows: [LedgerUIRange.Period] {
        let peak = max(1, ledgerYears.compactMap { years[$0]?.total }.max() ?? 1)
        return ledgerYears.map { item in
            let stats = years[item]
            let first = item == ledgerYears.last && item != currentYear
            return .init(
                id: "time-range-year-row-\(item)", title: String(localized: "\(item, format: .number.grouping(.never)) 年"),
                badge: item == currentYear ? String(localized: "至今") : first ? String(localized: "账本开始") : nil,
                note: stats.map { String(localized: "\($0.count) 笔") }, amount: stats.map { figure($0.total, compact: true) },
                ratio: Double(stats?.total ?? 0) / Double(peak), chosen: draft == .year(year: item), enabled: item <= currentYear)
        }
    }

    // MARK: - Custom

    private var days: LedgerUIRange.Days {
        .init(shortcuts: LedgerRangeShortcut.allCases.map { shortcut in
                  .init(id: shortcut.identifier, title: shortcut.title, chosen: pendingStart == nil && draft == shortcut.range(now: now))
              },
              start: pendingStart.map(LedgerDateRange.format) ?? draft.start, end: draft.end, pending: pendingStart != nil,
              today: LedgerDateRange.format(now), months: calendarMonths, spent: years.values.reduce(into: []) { $0.formUnion($1.days) })
    }

    /// First days of the months the calendar lists: a year before the
    /// earlier of the draft and today, through the later of the two.
    private var calendarMonths: [Date] {
        func firstOfMonth(_ date: Date) -> Date {
            calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        }
        let lower = calendar.date(byAdding: .month, value: -12, to: firstOfMonth(min(draft.startDate, now))) ?? now
        let upper = firstOfMonth(max(draft.endDate, now))
        var months: [Date] = []
        var cursor = lower
        while cursor <= upper, months.count < 600 {
            months.append(cursor)
            cursor = calendar.date(byAdding: .month, value: 1, to: cursor) ?? upper.addingTimeInterval(1)
        }
        return months
    }

    /// First tap picks the start, the second the end; a second tap before
    /// the start starts over from there.
    private func pick(_ date: Date) {
        LedgerFeedback.selection()
        if let start = pendingStart, date >= start {
            pendingStart = nil
            session.setDraftRange(.custom(start: start, end: date))
        } else {
            pendingStart = date
            session.setDraftRange(.custom(start: date, end: date))
        }
    }

    private var applyTitle: String {
        guard draft.preset == .custom else { return draft.displayTitle }
        if draft.start == draft.end { return LedgerDateLabel.monthDay(draft.startDate) }
        return spanText
    }

    // MARK: - Data

    private var wantedYears: [Int] {
        switch mode {
        case .month, .quarter: [year]
        case .year: ledgerYears
        case .custom:
            Array(Set(calendarMonths.map { calendar.component(.year, from: $0) })).sorted(by: >)
        }
    }

    /// Loads each year once per sheet; a year that fails just shows no figures.
    private func loadYears(_ wanted: [Int]) async {
        for item in wanted where years[item] == nil {
            guard !Task.isCancelled else { return }
            guard let days = try? await session.expenseByDay(start: "\(item)-01-01", end: "\(item)-12-31") else { continue }
            guard !Task.isCancelled else { return }
            years[item] = LedgerYearExpense(days)
        }
    }

    private func figure(_ minorUnits: Int, compact: Bool = false) -> String {
        guard session.amountsVisible else { return "••••" }
        return MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false,
                                maximumFractionDigits: compact ? 0 : nil)
    }
}
