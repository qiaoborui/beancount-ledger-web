import SwiftUI

struct LedgerTimeRangeButton: View {
    @EnvironmentObject private var session: LedgerSession

    var body: some View {
        Button {
            LedgerFeedback.selection()
            session.presentRangePicker()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .font(.system(size: 13, weight: .semibold))
                Text(session.selectedRange.toolbarTitle())
                    .font(.system(.body, weight: .medium).monospacedDigit())
                    .lineLimit(1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(session.isRangeLoading || session.isValuationCurrencyLoading)
        .accessibilityLabel("选择时间范围，当前为\(session.selectedRange.displayTitle)")
        .accessibilityValue("\(session.selectedRange.start) 至 \(session.selectedRange.end)")
        .accessibilityIdentifier("navigation-time-range")
    }
}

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
    @State private var scrolledToDraft = false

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
            VStack(spacing: 0) {
                hero
                modeBar
                if mode == .custom { customHeader }
                ScrollViewReader { proxy in
                    ScrollView {
                        switch mode {
                        case .month: monthPanel
                        case .quarter: quarterPanel
                        case .year: yearPanel
                        case .custom: customPanel
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onAppear { scrollToDraftMonth(proxy) }
                    .onChange(of: mode) { _, _ in scrolledToDraft = false; scrollToDraftMonth(proxy) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { dock }
            .background(BalancedPalette.page)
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

    // MARK: - Hero

    private var hero: some View {
        HStack(spacing: 4) {
            stepButton(delta: -1, systemImage: "chevron.left", label: String(localized: "上一周期"))
            VStack(spacing: 3) {
                Text(heroTitle)
                    .balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title)
                    .foregroundStyle(BalancedPalette.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("time-range-title")
                Text(heroMeta)
                    .balancedFont(size: LedgerType.note, relativeTo: .caption)
                    .foregroundStyle(BalancedPalette.meta)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            stepButton(delta: 1, systemImage: "chevron.right", label: String(localized: "下一周期"))
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    private func stepButton(delta: Int, systemImage: String, label: String) -> some View {
        Button {
            LedgerFeedback.light()
            browsingYear = nil
            session.moveDraftRange(by: delta)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(pendingStart == nil ? BalancedPalette.ink : BalancedPalette.ruleStrong)
        .disabled(pendingStart != nil)
        .accessibilityLabel(label)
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

    // MARK: - Mode bar

    private var modeBar: some View {
        HStack(spacing: 0) {
            ForEach(LedgerRangeMode.allCases) { item in
                let selected = item == mode
                Button { select(item) } label: {
                    Text(item.title)
                        .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                        .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(selected ? BalancedPalette.ink : .clear).frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("time-range-mode-\(item.rawValue)")
            }
        }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .padding(.horizontal, 20)
    }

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

    // MARK: - Year strip

    private var yearStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(ledgerYears.reversed(), id: \.self) { item in
                        let selected = item == year
                        Button {
                            LedgerFeedback.selection()
                            browsingYear = item
                        } label: {
                            HStack(spacing: 5) {
                                Text(verbatim: String(item))
                                if item == currentYear {
                                    Circle().frame(width: 4, height: 4).opacity(0.7)
                                }
                            }
                            .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                            .monospacedDigit()
                            .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.meta)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(selected ? BalancedPalette.mark : .clear, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(item)
                        .accessibilityLabel(Text(verbatim: String(localized: "\(item, format: .number.grouping(.never))年")))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("time-range-year-\(item)")
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(year, anchor: .trailing) }
        }
        .padding(.top, 8)
    }

    // MARK: - Month

    private var monthPanel: some View {
        VStack(spacing: 0) {
            yearStrip
            let stats = years[year]
            let peak = max(1, stats?.months.max() ?? 1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(1...12, id: \.self) { month in
                    monthCell(month, stats: stats, peak: peak)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            if let stats {
                HStack {
                    Text("格内为当月支出 · \(currency)")
                    Spacer()
                    Text("全年 \(figure(stats.total))").monospacedDigit()
                }
                .balancedFont(size: LedgerType.note, relativeTo: .caption)
                .foregroundStyle(BalancedPalette.meta)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
    }

    private func monthCell(_ month: Int, stats: LedgerYearExpense?, peak: Int) -> some View {
        let selected = draft.preset == .month && draftYear == year && calendar.component(.month, from: draft.startDate) == month
        let future = year > currentYear || (year == currentYear && month > currentMonth)
        let isCurrent = year == currentYear && month == currentMonth
        let amount = stats?.months[month - 1] ?? 0
        let ink = selected ? BalancedPalette.onMark : BalancedPalette.ink
        return Button {
            LedgerFeedback.selection()
            session.setDraftRange(.month(year: year, month: month))
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(LedgerDateLabel.month(number: month))
                        .balancedFont(size: LedgerType.body, weight: future ? .regular : .medium)
                        .foregroundStyle(future ? BalancedPalette.meta : ink)
                    Spacer(minLength: 0)
                    if isCurrent {
                        Text("本月").balancedFont(size: LedgerType.tiny, relativeTo: .caption2)
                            .foregroundStyle(ink.opacity(0.7))
                    }
                }
                Spacer(minLength: 4)
                if !future, stats != nil {
                    Text(figure(amount, compact: true))
                        .balancedFont(size: LedgerType.note, relativeTo: .caption)
                        .monospacedDigit()
                        .foregroundStyle(selected ? BalancedPalette.onMark.opacity(0.7) : BalancedPalette.meta)
                        .lineLimit(1)
                    ratioBar(Double(amount) / Double(peak), selected: selected)
                        .padding(.top, 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                    .fill(selected ? BalancedPalette.mark : future ? .clear : BalancedPalette.sunken)
            }
            .overlay {
                if future {
                    RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                        .strokeBorder(BalancedPalette.ruleStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(monthAccessibilityLabel(month, amount: stats == nil || future ? nil : amount)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("time-range-month-\(month)")
    }

    private func monthAccessibilityLabel(_ month: Int, amount: Int?) -> String {
        let name = LedgerDateRange.month(year: year, month: month).displayTitle
        guard let amount, session.amountsVisible else { return name }
        return String(localized: "\(name)，支出 \(MoneyText.format(minorUnits: amount, currency: currency))")
    }

    private func ratioBar(_ ratio: Double, selected: Bool) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(selected ? BalancedPalette.onMark.opacity(0.2) : BalancedPalette.rule)
                Capsule().fill(selected ? BalancedPalette.onMark.opacity(0.85) : BalancedPalette.edge)
                    .frame(width: proxy.size.width * min(1, max(0, ratio)))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    // MARK: - Quarter and year rows

    private var quarterPanel: some View {
        VStack(spacing: 0) {
            yearStrip
            let stats = years[year]
            let peak = max(1, (1...4).map { stats?.quarter($0) ?? 0 }.max() ?? 1)
            VStack(spacing: 0) {
                ForEach(1...4, id: \.self) { q in
                    let range = LedgerDateRange.quarter(year: year, quarter: q)
                    let selected = draft == range
                    let future = range.startDate > now
                    let running = !future && range.endDate >= calendar.startOfDay(for: now)
                    let months = String(localized: "\((q - 1) * 3 + 1) 月 – \(q * 3) 月")
                    periodRow(
                        title: String(localized: "第 \(q) 季度"),
                        badge: running ? String(localized: "进行中") : nil,
                        subtitle: stats.map { String(localized: "\(months) · \($0.quarterCount(q)) 笔") } ?? months,
                        amount: future ? nil : stats?.quarter(q),
                        ratio: Double(stats?.quarter(q) ?? 0) / Double(peak),
                        selected: selected,
                        disabled: future,
                        identifier: "time-range-quarter-\(q)"
                    ) {
                        session.setDraftRange(range)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
        }
    }

    private var yearPanel: some View {
        let peak = max(1, ledgerYears.compactMap { years[$0]?.total }.max() ?? 1)
        return VStack(spacing: 0) {
            ForEach(ledgerYears, id: \.self) { item in
                let stats = years[item]
                let first = item == ledgerYears.last && item != currentYear
                periodRow(
                    title: String(localized: "\(item, format: .number.grouping(.never)) 年"),
                    badge: item == currentYear ? String(localized: "至今") : first ? String(localized: "账本开始") : nil,
                    subtitle: stats.map { String(localized: "\($0.count) 笔") },
                    amount: stats?.total,
                    ratio: Double(stats?.total ?? 0) / Double(peak),
                    selected: draft == .year(year: item),
                    disabled: item > currentYear,
                    identifier: "time-range-year-row-\(item)"
                ) {
                    session.setDraftRange(.year(year: item))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    // swiftlint:disable:next function_parameter_count
    private func periodRow(title: String, badge: String?, subtitle: String?, amount: Int?, ratio: Double,
                           selected: Bool, disabled: Bool, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(BalancedPalette.ink)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .balancedFont(size: LedgerType.body, weight: selected ? .semibold : .text)
                            .foregroundStyle(disabled ? BalancedPalette.meta : BalancedPalette.ink)
                        if let badge {
                            Text(badge).balancedFont(size: LedgerType.note, relativeTo: .caption).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    if let subtitle {
                        Text(subtitle).balancedFont(size: LedgerType.note, relativeTo: .caption)
                            .foregroundStyle(BalancedPalette.meta).monospacedDigit()
                    }
                    if amount != nil {
                        ratioBar(ratio, selected: false).padding(.top, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let amount {
                    Text(figure(amount, compact: true))
                        .balancedFont(size: LedgerType.body)
                        .monospacedDigit()
                        .foregroundStyle(BalancedPalette.ink)
                }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Custom

    /// Shortcuts, the two ends and the weekday row stay put while the
    /// calendar under them scrolls.
    private var customHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(LedgerRangeShortcut.allCases) { shortcut in
                        let range = shortcut.range(now: now)
                        let selected = pendingStart == nil && draft == range
                        Button {
                            LedgerFeedback.selection()
                            pendingStart = nil
                            session.setDraftRange(range)
                        } label: {
                            Text(shortcut.title)
                                .balancedFont(size: LedgerType.note)
                                .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                                .padding(.horizontal, 11)
                                .frame(minHeight: 32)
                                .background(selected ? BalancedPalette.mark : .clear, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                                        .strokeBorder(selected ? BalancedPalette.ink : BalancedPalette.edge, lineWidth: 1)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("time-range-shortcut-\(shortcut.identifier)")
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .padding(.top, 6)

            HStack(alignment: .bottom, spacing: 10) {
                endField(title: String(localized: "开始"), value: draft.start, active: false)
                Text(verbatim: "→").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).padding(.bottom, 9)
                endField(title: String(localized: "结束"), value: pendingStart == nil ? draft.end : nil, active: pendingStart != nil)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            if pendingStart != nil {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").font(.system(size: 13))
                    Text("只想看这一天？直接按“查看”，开始和结束都是这一天。")
                }
                .balancedFont(size: LedgerType.note, relativeTo: .caption)
                .foregroundStyle(BalancedPalette.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.top, 10)
            }

            weekdayHeader.padding(.top, 14)
        }
    }

    private var customPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(calendarMonths, id: \.self) { month in
                    calendarMonth(month).id(month)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func endField(title: String, value: String?, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).balancedFont(size: LedgerType.note, relativeTo: .caption2).foregroundStyle(BalancedPalette.meta)
            Group {
                if let value {
                    Text(verbatim: value).font(.system(size: LedgerType.body, weight: .medium).monospacedDigit())
                        .foregroundStyle(BalancedPalette.ink)
                } else {
                    Text("点选日期").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .padding(.bottom, active ? 6 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(active ? BalancedPalette.ink : BalancedPalette.ruleStrong).frame(height: active ? 2 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private static let mondayFirst: [Int] = [2, 3, 4, 5, 6, 7, 1]

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(Self.mondayFirst, id: \.self) { weekday in
                Text(LedgerDateLabel.weekday(number: weekday).replacingOccurrences(of: "周", with: ""))
                    .balancedFont(size: LedgerType.note, relativeTo: .caption2)
                    .foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityHidden(true)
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

    private func calendarMonth(_ first: Date) -> some View {
        let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let leading = (calendar.component(.weekday, from: first) + 5) % 7
        let cells: [Date?] = Array(repeating: nil, count: leading)
            + (0..<days).map { calendar.date(byAdding: .day, value: $0, to: first) }
        return VStack(alignment: .leading, spacing: 6) {
            Text(LedgerDateLabel.yearMonth(first))
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .padding(.horizontal, 4)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, date in
                    if let date { dayCell(date) } else { Color.clear.frame(height: 40) }
                }
            }
        }
    }

    private func dayCell(_ date: Date) -> some View {
        let key = LedgerDateRange.format(date)
        let start = pendingStart.map(LedgerDateRange.format) ?? draft.start
        let end = pendingStart.map(LedgerDateRange.format) ?? draft.end
        let isStart = key == start
        let isEnd = key == end
        let inside = key > start && key < end
        let muted = pendingStart != nil && key < start
        let isToday = key == LedgerDateRange.format(now)
        let hasExpense = years[Int(key.prefix(4)) ?? 0]?.days.contains(key) ?? false
        return Button {
            pick(date)
        } label: {
            ZStack {
                // The range band runs edge to edge; its ends stop at the cell's centre.
                HStack(spacing: 0) {
                    BalancedPalette.sunken.opacity((inside || (isEnd && !isStart)) ? 1 : 0)
                    BalancedPalette.sunken.opacity((inside || (isStart && !isEnd)) ? 1 : 0)
                }
                .padding(.vertical, 1)
                Text(verbatim: String(calendar.component(.day, from: date)))
                    .balancedFont(size: LedgerType.body, weight: isStart || isEnd ? .semibold : .regular)
                    .monospacedDigit()
                    .foregroundStyle(isStart || isEnd ? BalancedPalette.onMark : BalancedPalette.ink)
                    .frame(width: 38, height: 38)
                    .background {
                        RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                            .fill(isStart || isEnd ? BalancedPalette.mark : .clear)
                    }
                    .overlay {
                        if isToday && !(isStart || isEnd) {
                            RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).strokeBorder(BalancedPalette.edge, lineWidth: 1)
                        }
                    }
                if hasExpense && !(isStart || isEnd) {
                    Circle().fill(BalancedPalette.meta).frame(width: 3, height: 3).offset(y: 14)
                }
            }
            .frame(height: 40)
            .opacity(muted ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(LedgerDateLabel.yearMonthDay(date)))
        .accessibilityAddTraits(isStart || isEnd ? .isSelected : [])
        .accessibilityIdentifier("time-range-day-\(key)")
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

    private func scrollToDraftMonth(_ proxy: ScrollViewProxy) {
        guard mode == .custom, !scrolledToDraft else { return }
        scrolledToDraft = true
        let first = calendar.date(from: calendar.dateComponents([.year, .month], from: draft.startDate)) ?? draft.startDate
        DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) }
    }

    // MARK: - Dock

    private var dock: some View {
        VStack(spacing: 9) {
            if mode == .custom {
                HStack {
                    Text("草稿，按下前页面不变")
                    Spacer()
                    Text("\(dayCount) 天").monospacedDigit()
                }
                .balancedFont(size: LedgerType.note, relativeTo: .caption)
                .foregroundStyle(BalancedPalette.meta)
            }
            Button {
                LedgerFeedback.selection()
                Task { await session.applyDraftRange() }
            } label: {
                Text("查看 \(applyTitle)")
                    .balancedFont(size: LedgerType.body, weight: .medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(BalancedPalette.onFill)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(BalancedPalette.fill, in: Capsule())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("apply-time-range")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(BalancedPalette.page)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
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
