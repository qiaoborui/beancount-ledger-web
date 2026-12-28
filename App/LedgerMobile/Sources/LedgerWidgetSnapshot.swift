import Foundation

/// Shared by the app and extension. Ledger dates are civil dates, independent of time zone.
enum LedgerWidgetLink {
    static func expenseDay(_ date: String) -> URL? {
        guard isValidDay(date) else { return nil }
        return URL(string: "ledger://transactions?date=\(date)")
    }

    static func expenseDay(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "ledger", url.host == "transactions",
              url.path.isEmpty, url.user == nil, url.password == nil, url.port == nil,
              url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1, items[0].name == "date",
              let date = items[0].value, isValidDay(date) else { return nil }
        return date
    }

    static func isValidDay(_ value: String) -> Bool {
        guard value.utf8.count == 10,
              value.utf8.enumerated().allSatisfy({ index, byte in
                  index == 4 || index == 7 ? byte == 45 : (48...57).contains(byte)
              }) else { return false }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]), (1...12).contains(parts[1]) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return false }
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return components.year == parts[0] && components.month == parts[1] && components.day == parts[2]
    }
}

struct LedgerWidgetSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2

    let schemaVersion: Int
    var updatedAt: Date
    let expense: LedgerWidgetExpenseSnapshot
    let accounts: [LedgerWidgetAccountSnapshot]
    let imports: [LedgerWidgetImportSnapshot]
    var importsUpdatedAt: Date?
    var insights: LedgerWidgetExpenseInsights? = nil
    /// The budgets in progress; nil when they could not be read.
    var budget: LedgerWidgetBudgetSnapshot? = nil

    init(
        schemaVersion: Int = currentSchemaVersion,
        updatedAt: Date,
        expense: LedgerWidgetExpenseSnapshot,
        accounts: [LedgerWidgetAccountSnapshot],
        imports: [LedgerWidgetImportSnapshot] = [],
        importsUpdatedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.expense = expense
        self.accounts = accounts
        self.imports = imports
        self.importsUpdatedAt = importsUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        expense = try container.decode(LedgerWidgetExpenseSnapshot.self, forKey: .expense)
        accounts = try container.decode([LedgerWidgetAccountSnapshot].self, forKey: .accounts)
        imports = try container.decodeIfPresent([LedgerWidgetImportSnapshot].self, forKey: .imports) ?? []
        importsUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .importsUpdatedAt)
        insights = try container.decodeIfPresent(LedgerWidgetExpenseInsights.self, forKey: .insights)
        // One an earlier version kept has another shape; the other widgets don't need it.
        budget = try? container.decodeIfPresent(LedgerWidgetBudgetSnapshot.self, forKey: .budget)
    }

    /// Whether its week, month and year were cut on this day. The ledger can
    /// stay on one revision for days while the periods move on.
    func covers(today: String) -> Bool {
        insights?.history.end == LedgerWidgetDates.adding(1, to: today)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case expense
        case accounts
        case imports
        case importsUpdatedAt
        case insights
        case budget
    }
}

/// The budgets to look at first. What depends on the day is worked out when
/// the widget draws, so it stays right on a day the app is not opened.
struct LedgerWidgetBudgetSnapshot: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let key: String
        let label: String
        /// The first and last day of its period.
        let start: String
        let end: String
        let currency: String
        let limit: Int
        let used: Int
        /// Filled by recurring entries, so it keeps no pace.
        let fixed: Bool

        var id: String { key }
        var remaining: Int { limit - used }
        var isOver: Bool { used > limit }
        var ratio: Double { limit > 0 ? Double(used) / Double(limit) : isOver ? 1 : 0 }

        /// The day of the period, from 1, and how many it has; nil outside it.
        func day(now: Date, calendar: Calendar = .current) -> (day: Int, days: Int)? {
            let today = LedgerWidgetDates.localDay(now, calendar: calendar)
            guard start <= today, today <= end, let first = LedgerWidgetDates.date(start), let last = LedgerWidgetDates.date(end),
                  let date = LedgerWidgetDates.date(today) else { return nil }
            func days(_ date: Date) -> Int { Int((date.timeIntervalSince(first) / 86_400).rounded()) + 1 }
            return (days(date), days(last))
        }

        /// What can be spent a day until the period ends, today included.
        func perDay(now: Date, calendar: Calendar = .current) -> Int? {
            fixed ? nil : day(now: now, calendar: calendar).map { max(0, remaining) / ($0.days - $0.day + 1) }
        }
    }

    /// The one put first, then up to three others; empty without budgets.
    let items: [Item]

    /// The ones whose period has not ended since the app last wrote them.
    func current(now: Date, calendar: Calendar = .current) -> [Item] {
        items.filter { $0.day(now: now, calendar: calendar) != nil }
    }
}

/// Additive payload: old servers keep supporting the monthly overview.
struct LedgerWidgetExpenseInsights: Codable, Equatable, Sendable {
    var updatedAt: String
    let week: LedgerWidgetExpenseSnapshot
    let year: LedgerWidgetExpenseSnapshot
    let history: LedgerWidgetExpenseSnapshot

    var date: Date? { ISO8601DateFormatter().date(from: updatedAt) }
}

enum LedgerWidgetPeriod: String, Codable, CaseIterable, Sendable {
    case week, month, year
    var title: String {
        switch self {
        case .week: String(localized: "本周消费")
        case .month: String(localized: "本月消费")
        case .year: String(localized: "本年消费")
        }
    }

    /// Period name without "spending", for the circular Lock Screen widget.
    var shortTitle: String {
        switch self {
        case .week: String(localized: "本周")
        case .month: String(localized: "本月")
        case .year: String(localized: "本年")
        }
    }

    func expense(in snapshot: LedgerWidgetSnapshot) -> LedgerWidgetExpenseSnapshot? {
        switch self {
        case .week: snapshot.insights?.week
        case .month: snapshot.expense
        case .year: snapshot.insights?.year
        }
    }

    func currentExpense(in snapshot: LedgerWidgetSnapshot, now: Date) -> LedgerWidgetExpenseSnapshot? {
        guard let expense = expense(in: snapshot) else { return nil }
        let today = LedgerWidgetDates.localDay(now)
        guard expense.start <= today, today < expense.end else { return nil }
        return expense
    }
}

enum LedgerWidgetDates {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.firstWeekday = 2
        return value
    }

    static func date(_ day: String) -> Date? {
        guard LedgerWidgetLink.isValidDay(day) else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// The device's civil day for `date`. Periods are civil ranges, so "today"
    /// is read on the wall clock, unlike `day(_:)`, which reads UTC.
    static func localDay(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func adding(_ days: Int, to day: String) -> String {
        guard let date = date(day), let result = calendar.date(byAdding: .day, value: days, to: date) else { return day }
        return self.day(result)
    }

    static func weekStart(_ day: String) -> String {
        guard let date = date(day) else { return day }
        return adding(-((calendar.component(.weekday, from: date) + 5) % 7), to: day)
    }

    /// Expands only the explicitly covered range, retaining source values.
    static func series(_ expense: LedgerWidgetExpenseSnapshot, start: String, end: String) -> [LedgerWidgetDailyExpense] {
        guard start >= expense.start, end <= expense.end, start < end,
              let first = date(start), let last = date(end),
              let count = calendar.dateComponents([.day], from: first, to: last).day,
              count <= 366 else { return [] }
        let amounts = Dictionary(grouping: expense.dailySeries, by: \.date).mapValues { $0.reduce(0) { $0 + $1.amount } }
        return (0..<count).map { offset in
            let value = adding(offset, to: start)
            return LedgerWidgetDailyExpense(date: value, amount: amounts[value, default: 0])
        }
    }
}

struct LedgerWidgetExpenseSnapshot: Codable, Equatable, Sendable {
    let periodTitle: String
    let start: String
    let end: String
    let currency: String
    let amount: Int
    let transactionCount: Int
    let yearOverYearPercentage: Double?
    let categories: [LedgerWidgetExpenseCategory]
    let dailySeries: [LedgerWidgetDailyExpense]

    /// Days of the period that have begun by `now`: 0 before the period, its
    /// full length after it. Callers dividing by it guard against 0.
    func elapsedDays(now: Date, calendar: Calendar = .current) -> Int {
        guard let first = LedgerWidgetDates.date(start), let last = LedgerWidgetDates.date(end),
              let length = LedgerWidgetDates.calendar.dateComponents([.day], from: first, to: last).day,
              length > 0 else { return 0 }
        let today = LedgerWidgetDates.localDay(now, calendar: calendar)
        guard today >= start else { return 0 }
        guard today < end, let current = LedgerWidgetDates.date(today) else { return length }
        return (LedgerWidgetDates.calendar.dateComponents([.day], from: first, to: current).day ?? 0) + 1
    }

    /// Expense on one civil day of the period. The daily series omits days
    /// that net to zero or below, so a missing day inside the period is 0; a
    /// day outside it is unknown. It need not add up to `amount`.
    func amount(onDay day: String) -> Int? {
        guard LedgerWidgetLink.isValidDay(day), start <= day, day < end else { return nil }
        return dailySeries.reduce(0) { $1.date == day ? $0 + $1.amount : $0 }
    }
}

struct LedgerWidgetExpenseCategory: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let label: String
    let amount: Int

    var id: String { account }
}

struct LedgerWidgetDailyExpense: Codable, Equatable, Identifiable, Sendable {
    let date: String
    let amount: Int

    var id: String { date }
}

struct LedgerWidgetAccountSnapshot: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let label: String
    let group: String
    let currency: String
    let balance: Int
    let valuationCurrency: String
    let valuation: Int?

    var id: String { account }
    var isLiability: Bool { account.hasPrefix("Liabilities:") }
}

/// Net worth from the balances the snapshot already carries. Rows are summed
/// per currency, never keyed by `id`: one account appears once per currency.
enum LedgerWidgetNetWorth {
    struct Total: Equatable, Sendable {
        let currency: String
        /// Signed sums in minor units; liabilities are normally negative.
        let assets: Int
        let liabilities: Int
        var net: Int { assets + liabilities }
    }

    static func summarize(_ rows: [LedgerWidgetAccountSnapshot]) -> [Total] {
        var assets: [String: Int] = [:]
        var liabilities: [String: Int] = [:]
        for row in rows {
            if row.isLiability {
                liabilities[row.currency, default: 0] += row.balance
            } else {
                assets[row.currency, default: 0] += row.balance
            }
        }
        return Set(assets.keys).union(liabilities.keys).sorted().map {
            Total(currency: $0, assets: assets[$0] ?? 0, liabilities: liabilities[$0] ?? 0)
        }
    }

    /// The only total worth showing: a sum across currencies would need rates.
    static func single(_ rows: [LedgerWidgetAccountSnapshot]) -> Total? {
        let totals = summarize(rows)
        return totals.count == 1 ? totals[0] : nil
    }
}

struct LedgerWidgetImportSnapshot: Codable, Equatable, Identifiable, Sendable {
    let provider: String
    let label: String
    let coverageStart: String?
    let coverageEnd: String?

    var id: String { provider }
    var latestCoverageDate: String? { coverageEnd ?? coverageStart }
}

struct LedgerWidgetSnapshotStore: Sendable {
    static let appGroupIdentifier = LedgerSharedAccess.current.appGroupIdentifier
    static let snapshotKey = "ledger.widgets.snapshot.v1"
    static let snapshotAttemptKey = "ledger.widgets.snapshot-attempt.v1"
    /// Ledger revision the stored snapshot was built from. Automatic sync reads
    /// this to skip rebuilding five identical reports on a periodic tick. It is
    /// written next to the snapshot but never read by the widget extension, so
    /// it cannot change what a widget renders.
    static let snapshotRevisionKey = "ledger.widgets.snapshot-revision.v1"
    static let shared = LedgerWidgetSnapshotStore()

    let suiteName: String
    private let coordinator: LedgerWidgetSharedStoreCoordinator

    init(suiteName: String = appGroupIdentifier, lockDirectory: URL? = nil) {
        self.suiteName = suiteName
        coordinator = LedgerWidgetSharedStoreCoordinator(suiteName: suiteName, lockDirectory: lockDirectory)
    }

    func load() -> LedgerWidgetSnapshot? { loadState().snapshot }

    /// Revision the currently stored snapshot was built from, if known.
    func publishedRevision() -> UUID? {
        (try? coordinator.withLock {
            guard let defaults else { return nil }
            return defaults.string(forKey: Self.snapshotRevisionKey).flatMap(UUID.init(uuidString:))
        }) ?? nil
    }

    func loadState() -> LedgerWidgetSnapshotState {
        (try? coordinator.withLock {
            guard let defaults else { return LedgerWidgetSnapshotState(snapshot: nil, attemptedAt: nil) }
            _ = defaults.synchronize()
            return LedgerWidgetSnapshotState(
                snapshot: load(from: defaults),
                attemptedAt: defaults.object(forKey: Self.snapshotAttemptKey) as? Date
            )
        }) ?? LedgerWidgetSnapshotState(snapshot: nil, attemptedAt: nil)
    }

    func save(_ snapshot: LedgerWidgetSnapshot, revisionID: UUID? = nil) throws {
        try coordinator.withLock {
            guard let defaults else { throw LedgerWidgetSnapshotStoreError.unavailable }
            defaults.set(try JSONEncoder().encode(snapshot), forKey: Self.snapshotKey)
            defaults.removeObject(forKey: Self.snapshotAttemptKey)
            Self.storeRevision(revisionID, in: defaults)
            _ = defaults.synchronize()
        }
    }

    /// Whether the stored snapshot was built from this revision on this day.
    func isCurrent(revisionID: UUID?, today: String) -> Bool {
        guard let revisionID, revisionID == publishedRevision() else { return false }
        return load()?.covers(today: today) == true
    }

    /// Moves the time a still current snapshot shows to `now`, after a sync
    /// found nothing newer. False when another snapshot took its place.
    func confirmCurrent(revisionID: UUID, today: String, now: Date) throws -> Bool {
        try coordinator.withLock {
            guard let defaults else { throw LedgerWidgetSnapshotStoreError.unavailable }
            _ = defaults.synchronize()
            guard defaults.string(forKey: Self.snapshotRevisionKey) == revisionID.uuidString,
                  var snapshot = load(from: defaults), snapshot.covers(today: today),
                  snapshot.updatedAt < now else { return false }
            snapshot.updatedAt = now
            snapshot.importsUpdatedAt = snapshot.importsUpdatedAt.map { _ in now }
            snapshot.insights?.updatedAt = ISO8601DateFormatter().string(from: now)
            defaults.set(try JSONEncoder().encode(snapshot), forKey: Self.snapshotKey)
            defaults.set(now, forKey: Self.snapshotAttemptKey)
            _ = defaults.synchronize()
            return true
        }
    }

    private static func storeRevision(_ revisionID: UUID?, in defaults: UserDefaults) {
        if let revisionID {
            defaults.set(revisionID.uuidString, forKey: snapshotRevisionKey)
        } else {
            defaults.removeObject(forKey: snapshotRevisionKey)
        }
    }

    @discardableResult
    func saveIfNewer(
        _ snapshot: LedgerWidgetSnapshot,
        attemptedAt: Date,
        revisionID: UUID? = nil,
        recoveringFutureState expected: LedgerWidgetSnapshotState? = nil
    ) throws -> Bool {
        try coordinator.withLock {
            guard let defaults else { throw LedgerWidgetSnapshotStoreError.unavailable }
            _ = defaults.synchronize()
            let current = LedgerWidgetSnapshotState(
                snapshot: load(from: defaults),
                attemptedAt: defaults.object(forKey: Self.snapshotAttemptKey) as? Date
            )
            // Clock correction can put both the cached payload and its write time in the future.
            // Recover only the exact state this request observed, under the shared-store lock.
            // Server timestamps can be slightly later than the request's start time.
            let toleratedResponseTime = attemptedAt.addingTimeInterval(60)
            let recoversClockSkew = expected == current
                && current.snapshot != nil
                && current.isFuture(relativeTo: toleratedResponseTime)
                && snapshot.updatedAt <= toleratedResponseTime
            if !recoversClockSkew {
                if let currentAttempt = current.attemptedAt, currentAttempt > attemptedAt { return false }
                if let stored = current.snapshot, stored.updatedAt > snapshot.updatedAt { return false }
            }
            defaults.set(try JSONEncoder().encode(snapshot), forKey: Self.snapshotKey)
            defaults.set(attemptedAt, forKey: Self.snapshotAttemptKey)
            Self.storeRevision(revisionID, in: defaults)
            _ = defaults.synchronize()
            return true
        }
    }

    func clear() {
        try? coordinator.withLock {
            defaults?.removeObject(forKey: Self.snapshotKey)
            defaults?.removeObject(forKey: Self.snapshotAttemptKey)
            defaults?.removeObject(forKey: Self.snapshotRevisionKey)
            _ = defaults?.synchronize()
        }
    }

    func clear(ifCurrentEquals snapshot: LedgerWidgetSnapshot, attemptedAt: Date) {
        try? coordinator.withLock {
            guard let defaults else { return }
            _ = defaults.synchronize()
            guard defaults.object(forKey: Self.snapshotAttemptKey) as? Date == attemptedAt,
                  load(from: defaults) == snapshot else { return }
            defaults.removeObject(forKey: Self.snapshotKey)
            defaults.removeObject(forKey: Self.snapshotAttemptKey)
            _ = defaults.synchronize()
        }
    }

    private func load(from defaults: UserDefaults) -> LedgerWidgetSnapshot? {
        guard let data = defaults.data(forKey: Self.snapshotKey),
              let snapshot = try? JSONDecoder().decode(LedgerWidgetSnapshot.self, from: data),
              (1...LedgerWidgetSnapshot.currentSchemaVersion).contains(snapshot.schemaVersion) else {
            return nil
        }

        guard snapshot.schemaVersion < LedgerWidgetSnapshot.currentSchemaVersion else {
            return snapshot
        }

        let migrated = LedgerWidgetSnapshot(
            updatedAt: snapshot.updatedAt,
            expense: snapshot.expense,
            accounts: snapshot.accounts,
            imports: snapshot.imports,
            importsUpdatedAt: snapshot.importsUpdatedAt
        )
        if let data = try? JSONEncoder().encode(migrated) {
            defaults.set(data, forKey: Self.snapshotKey)
        }
        return migrated
    }

    private var defaults: UserDefaults? {
        UserDefaults(suiteName: suiteName)
    }
}

enum LedgerWidgetSnapshotStoreError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        String(localized: "无法访问小组件共享空间")
    }
}

struct LedgerWidgetSnapshotState: Equatable, Sendable {
    let snapshot: LedgerWidgetSnapshot?
    let attemptedAt: Date?

    func isFuture(relativeTo date: Date) -> Bool {
        (snapshot.map { $0.updatedAt > date } ?? false) || (attemptedAt.map { $0 > date } ?? false)
    }
}
