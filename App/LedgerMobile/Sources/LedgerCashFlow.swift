import Foundation

// 现金流, as plain values and pure functions.
//
// The engine (`/api/ledger/cash-flow`) lists what is likely to come in and go
// out of the everyday accounts over the next 90 days. Which of it counts, and
// the balance that should not be gone under, are the user's choices, so the
// forecast is put together here and answers to them at once.

/// What the engine expects. Money is in hundredths of `currency`.
struct LedgerCashFlowReport: Decodable, Equatable, Sendable {
    let date: String
    let currency: String
    /// Every account that could count, the largest balance first.
    let accounts: [LedgerCashFlowAccount]
    /// The balance of the counted accounts on the days up to today's.
    let past: [Int]
    let flows: [LedgerCashFlowItem]
    let cards: [LedgerCashFlowCard]
    let found: [LedgerCashFlowFound]
    let planned: [LedgerCashFlowPlanned]
    let daily: LedgerCashFlowDaily
    let ignored: Int

    var counted: [LedgerCashFlowAccount] { accounts.filter(\.counted) }
}

struct LedgerCashFlowAccount: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let label: String
    let balance: Int
    let counted: Bool

    var id: String { account }
}

/// One sum on one day; a positive amount comes in.
struct LedgerCashFlowItem: Decodable, Equatable, Sendable {
    enum Source: String, Decodable, Sendable { case card, recurring, found, planned, ledger }
    /// What a card's bill was made from.
    enum Basis: String, Decodable, Sendable { case billed, open, usual }

    let date: String
    let name: String
    let amount: Int
    let source: Source
    let key: String
    var basis: Basis?
    /// The day it was expected, when that has passed without it.
    var due: String?
}

struct LedgerCashFlowCard: Decodable, Equatable, Identifiable, Sendable {
    enum DueFrom: String, Decodable, Sendable { case ledger, history, `default` }

    let account: String
    let label: String
    let dueDay: Int
    let dueFrom: DueFrom
    let counted: Bool

    var id: String { account }
}

/// Income or a payment the history repeats every month without a rule.
struct LedgerCashFlowFound: Decodable, Equatable, Identifiable, Sendable {
    let key: String
    let name: String
    let account: String
    let amount: Int
    let day: Int

    var id: String { key }
}

/// Something the user expects, kept in `cash-flow.bean`.
struct LedgerCashFlowPlanned: Decodable, Equatable, Identifiable, Sendable {
    enum State: String, Decodable, Sendable { case waiting, done, past }

    let id: String
    let name: String
    let date: String
    let yearly: Bool
    let currency: String
    let amount: Int
    let added: String
    let state: State
}

/// Everyday spending: a sum for each coming day, and what it is made of.
struct LedgerCashFlowDaily: Decodable, Equatable, Sendable {
    struct Part: Decodable, Equatable, Sendable {
        /// The budget's key; empty for what no budget covers.
        let budget: String
        let name: String
        let accounts: [String]
        let amount: Int
        var until: String?
    }

    let days: [Int]
    let parts: [Part]
    /// How many days the averages are over.
    let history: Int

    var byBudget: Bool { parts.contains { !$0.budget.isEmpty } }
}

/// The user's choices for one ledger, kept on the device.
struct LedgerCashFlowSettings: Codable, Equatable, Sendable {
    /// 安全线: the balance not to go under; nil when none is set.
    var line: Int?
    /// The currency `line` is in. Shown in another one, there is no line.
    var lineCurrency = ""
    /// The accounts that count; empty leaves it to the engine.
    var accounts: [String] = []
    /// Found series the user took out.
    var skipped: Set<String> = []

    func line(in currency: String) -> Int? { lineCurrency == currency ? line : nil }

    private static func key(_ ledger: UUID) -> String { "ledger.cash-flow." + ledger.uuidString }

    static func load(_ ledger: UUID, defaults: UserDefaults = .standard) -> Self {
        defaults.data(forKey: key(ledger)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(_ ledger: UUID, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(ledger))
    }
}

/// The balance of the counted accounts, day by day, from the report and the
/// user's choices.
struct LedgerCashFlowForecast: Equatable, Sendable {
    /// How far ahead the page looks.
    static let spans = [30, 60, 90]

    struct Day: Equatable, Sendable {
        /// Days from today: negative before it.
        let offset: Int
        let date: String
        /// At the end of the day.
        let balance: Int
    }

    let currency: String
    /// Today and the coming days.
    let days: [Day]
    /// A few days before today, for the chart.
    let past: [Day]
    let items: [LedgerCashFlowItem]
    /// Everyday spending of the coming days, tomorrow's first.
    let daily: [Int]
    let line: Int?

    /// `extra` is one more expected sum, not saved yet, in place of the
    /// planned one with the same key.
    init(_ report: LedgerCashFlowReport, settings: LedgerCashFlowSettings, span: Int, extra: LedgerCashFlowItem? = nil) {
        let today = report.date
        let last = LedgerWidgetDates.adding(span, to: today)
        currency = report.currency
        line = settings.line(in: report.currency)
        var items = report.flows.filter {
            $0.date <= last && !($0.source == .found && settings.skipped.contains($0.key))
                && !($0.source == .planned && $0.key == extra?.key)
        }
        if let extra, extra.date <= last {
            let date = max(extra.date, LedgerWidgetDates.adding(1, to: today))
            items.append(LedgerCashFlowItem(date: date, name: extra.name, amount: extra.amount, source: extra.source, key: extra.key))
            items = items.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
        }
        self.items = items
        daily = Array(report.daily.days.prefix(span))
        let change = Dictionary(grouping: items, by: \.date).mapValues { $0.reduce(0) { $0 + $1.amount } }
        var balance = report.past.last ?? 0
        var days = [Day(offset: 0, date: today, balance: balance)]
        for offset in 1...max(1, span) {
            let date = LedgerWidgetDates.adding(offset, to: today)
            balance += (change[date] ?? 0) - (daily.indices.contains(offset - 1) ? daily[offset - 1] : 0)
            days.append(Day(offset: offset, date: date, balance: balance))
        }
        self.days = days
        // About a fifth of the chart.
        past = report.past.dropLast().suffix(max(7, span * 2 / 9)).reversed().enumerated().map { index, balance in
            Day(offset: -index - 1, date: LedgerWidgetDates.adding(-index - 1, to: today), balance: balance)
        }.reversed()
    }

    /// Without a line of the user's own it is zero: money that is not there.
    var floor: Int { line ?? 0 }

    /// The first day with the least left.
    var lowest: Day { days.min { $0.balance < $1.balance } ?? days[0] }

    var isShort: Bool { lowest.balance < floor }

    /// The day the balance first goes under the line; nil when it stays over
    /// it, or is under it already.
    var dip: Day? {
        guard days[0].balance >= floor else { return nil }
        return days.first { $0.balance < floor }
    }

    /// The first day after the lowest one that is back at the line.
    var recovery: Day? {
        guard isShort else { return nil }
        return days.first { $0.offset > lowest.offset && $0.balance >= floor }
    }

    func day(_ offset: Int) -> Day? {
        offset < 0 ? past.first { $0.offset == offset } : days.indices.contains(offset) ? days[offset] : nil
    }

    func items(on date: String) -> [LedgerCashFlowItem] { items.filter { $0.date == date } }

    /// Everyday spending on a coming day.
    func spending(on day: Day) -> Int { daily.indices.contains(day.offset - 1) ? daily[day.offset - 1] : 0 }

    /// What a day before today or today itself changed.
    func change(on day: Day) -> Int? { self.day(day.offset - 1).map { day.balance - $0.balance } }
}

/// The balance line in pieces, each of one look: known or forecast, over the
/// line or under it.
struct LedgerCashFlowStretch: Equatable, Identifiable, Sendable {
    struct Point: Equatable, Sendable {
        let day: Double
        let balance: Double
    }

    let id: Int
    let isForecast: Bool
    let isShort: Bool
    var points: [Point]

    static func of(_ forecast: LedgerCashFlowForecast) -> [Self] {
        let floor = Double(forecast.floor)
        var stretches: [Self] = []
        func add(_ from: Point, _ to: Point, isForecast: Bool, isShort: Bool) {
            if let last = stretches.last, last.isForecast == isForecast, last.isShort == isShort {
                stretches[stretches.count - 1].points.append(to)
            } else {
                stretches.append(Self(id: stretches.count, isForecast: isForecast, isShort: isShort, points: [from, to]))
            }
        }
        let points = (forecast.past + forecast.days).map { Point(day: Double($0.offset), balance: Double($0.balance)) }
        for (from, to) in zip(points, points.dropFirst()) {
            let isForecast = to.day > 0
            if min(from.balance, to.balance) < floor, max(from.balance, to.balance) > floor {
                let share = (floor - from.balance) / (to.balance - from.balance)
                let crossing = Point(day: from.day + share, balance: floor)
                add(from, crossing, isForecast: isForecast, isShort: from.balance < floor)
                add(crossing, to, isForecast: isForecast, isShort: to.balance < floor)
            } else {
                add(from, to, isForecast: isForecast, isShort: min(from.balance, to.balance) < floor)
            }
        }
        return stretches
    }
}

/// 要低于安全线时提醒: one notification, three days before the balance goes
/// under the line. The forecast moves a little with every entry, so what was
/// told is remembered and the same dip is not told again.
enum LedgerCashFlowReminders {
    static let source = "cash-flow"
    static let url = URL(string: "ledger://cash-flow")!
    static let time = LedgerReminderTime(hour: 9, minute: 0)
    static let daysBefore = 3
    /// How far ahead it looks.
    static let span = 30

    struct State: Codable, Equatable, Sendable {
        /// The day the balance goes under the line.
        let dip: String
        let fire: Date
    }

    /// What to keep in mind and pending, now that the balance goes under the
    /// line on `dip`, or does not.
    static func next(dip: String?, last: State?, now: Date, calendar: Calendar) -> State? {
        let told = last.flatMap { $0.fire <= now ? $0 : nil }
        guard let dip, let day = LedgerDateRange.parse(dip),
              let notice = calendar.date(byAdding: .day, value: -daysBefore, to: day),
              var fire = LedgerReminderPlanner.at(time, on: notice, calendar: calendar) else { return told }
        if let told, let before = LedgerDayNumber.of(told.dip), let after = LedgerDayNumber.of(dip), abs(after - before) <= 7 { return told }
        if fire <= now {
            // Under three days left: at the next nine o'clock.
            guard let today = LedgerReminderPlanner.at(time, on: now, calendar: calendar) else { return told }
            fire = today > now ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
        }
        return State(dip: dip, fire: fire)
    }

    /// No amounts: a notification shows on a locked phone.
    static func contribution(_ state: State?, now: Date) -> LedgerReminderContribution {
        guard let state, state.fire > now else { return LedgerReminderContribution() }
        let day = LedgerDateRange.parse(state.dip).map(LedgerDateLabel.monthDay) ?? state.dip
        return LedgerReminderContribution(occurrences: [
            LedgerReminderOccurrence(kind: .cashFlow, fireDate: state.fire, title: String(localized: "现金要低于安全线了"),
                body: String(localized: "按现在的估算，\(day)会低于你设的安全线。"),
                categoryIdentifier: LedgerReminderNotification.plainCategory, url: url),
        ])
    }
}
