import Foundation

enum LedgerDestination: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case overview
    case incomeExpense
    case investments
    case query
    case agent
    case imports
    case transactions
    case accounts
    case settings
    case search

    static let compactTabLimit = 3
    static let defaultCompactTabs: [LedgerDestination] = [.overview, .transactions, .accounts]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: String(localized: "财务概览")
        case .incomeExpense: String(localized: "收支分析")
        case .investments: String(localized: "投资")
        case .query: String(localized: "查询")
        case .agent: String(localized: "Pilot")
        case .imports: String(localized: "导入")
        case .transactions: String(localized: "交易账本")
        case .accounts: String(localized: "账户")
        case .settings: String(localized: "设置")
        case .search: String(localized: "搜索")
        }
    }

    var compactTitle: String {
        switch self {
        case .overview: String(localized: "概览")
        case .incomeExpense: String(localized: "收支")
        case .investments: String(localized: "投资")
        case .query: String(localized: "查询")
        case .agent: String(localized: "Pilot")
        case .imports: String(localized: "导入")
        case .transactions: String(localized: "交易")
        case .accounts: String(localized: "账户")
        case .settings: String(localized: "更多")
        case .search: String(localized: "搜索")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "house"
        case .incomeExpense: "chart.bar.xaxis"
        case .investments: "chart.pie"
        case .query: "cylinder.split.1x2"
        case .agent: "bubble.left.and.text.bubble.right"
        case .imports: "tray.and.arrow.down"
        case .transactions: "list.bullet"
        case .accounts: "book.closed"
        case .settings: "gearshape"
        case .search: "magnifyingglass"
        }
    }

    /// The name under a bottom tab: 交易账本 is 流水 there.
    var barTitle: String {
        self == .transactions ? String(localized: "流水") : compactTitle
    }

    /// Pilot is not a tab choice: where it can run it is always the first
    /// tab, and elsewhere it lives in 更多. Search is an ordinary tab choice.
    static var compactTabCandidates: [LedgerDestination] {
        allCases.filter { $0 != .settings && $0 != .agent }
    }

    static func normalizedCompactTabs(_ destinations: [LedgerDestination]) -> [LedgerDestination] {
        var seen = Set<LedgerDestination>()
        let normalized = destinations
            .filter { $0 != .settings && $0 != .agent && seen.insert($0).inserted }
            .prefix(compactTabLimit)
        return normalized.isEmpty ? defaultCompactTabs : Array(normalized)
    }

    /// A saved tab list from before the assistant left the tab choices puts
    /// search where Pilot was, so the bar keeps the same number of tabs.
    static func migratedCompactTabs(_ destinations: [LedgerDestination]) -> [LedgerDestination] {
        normalizedCompactTabs(destinations.map { $0 == .agent ? .search : $0 })
    }

    /// The destinations a compact tab selects directly. Where the assistant
    /// runs it is the first of them; where it can't, search keeps its
    /// floating button beside the tab bar.
    static func compactDirectDestinations(_ tabs: [LedgerDestination], agentIsTab: Bool) -> [LedgerDestination] {
        if agentIsTab { return [.agent] + tabs }
        return tabs.contains(.search) ? tabs : tabs + [.search]
    }

    /// The icon bar of a local ledger, left to right: Pilot, the chosen tabs
    /// and 更多.
    static func iconBarDestinations(_ tabs: [LedgerDestination]) -> [LedgerDestination] {
        [.agent] + tabs + [.settings]
    }

    /// Pages that aren't tabs open from 更多.
    func isCompactOverflow(in destinations: [LedgerDestination]) -> Bool {
        self != .settings && !destinations.contains(self)
    }

    func compactSelection(in destinations: [LedgerDestination]) -> LedgerDestination {
        isCompactOverflow(in: destinations) ? .settings : self
    }

    static func stored(_ rawValue: String) -> LedgerDestination {
        LedgerDestination(rawValue: rawValue) ?? .overview
    }
}

/// Launches that skip 启动时打开 (`LedgerLaunchPage`) and the greeting on a
/// first ledger.
enum LedgerAgentLaunch {
    /// A UI test or preview fixture launch, which expects the ledger's tabs.
    static var isFixture: Bool {
        ProcessInfo.processInfo.arguments.contains {
            $0.hasPrefix("--safe-") || $0.hasPrefix("--local-") || $0.hasPrefix("--initial-tab=")
        }
    }
}

/// 启动时打开: where a cold launch lands when Pilot can run. The assistant
/// is the first tab, so either way it is one tap away.
enum LedgerLaunchPage: String, CaseIterable, Identifiable, Sendable {
    /// Pilot, the way a chat app opens on its chat.
    case assistant
    /// The first ledger tab (概览 unless the bar was changed).
    case ledger

    static let defaultsKey = "ledger.launch.page"
    /// The switch Pilot 设置 had before this setting: 打开 App 时进入 Pilot.
    static let legacyDefaultsKey = "ledger.agent.opensAtLaunch"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .assistant: String(localized: "Pilot")
        case .ledger: String(localized: "账本")
        }
    }

    var detail: String {
        switch self {
        case .assistant: String(localized: "像聊天 App 一样，打开就能问")
        case .ledger: String(localized: "打开就是底部的第一个账本页面")
        }
    }

    /// The saved choice; someone who turned 打开 App 时进入 Pilot off lands on
    /// the ledger.
    static func stored(in defaults: UserDefaults = .standard) -> LedgerLaunchPage {
        if let raw = defaults.string(forKey: defaultsKey), let page = LedgerLaunchPage(rawValue: raw) {
            return page
        }
        if defaults.object(forKey: legacyDefaultsKey) != nil {
            return defaults.bool(forKey: legacyDefaultsKey) ? .assistant : .ledger
        }
        return .assistant
    }

    func store(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
        defaults.removeObject(forKey: Self.legacyDefaultsKey)
    }

    /// The tab a cold launch selects, given the bar's tabs.
    func destination(tabs: [LedgerDestination]) -> LedgerDestination {
        switch self {
        case .assistant: .agent
        case .ledger: tabs.first ?? .overview
        }
    }
}

enum LedgerDateRangePreset: String, CaseIterable, Equatable, Sendable {
    case month
    case quarter
    case year
    case custom

    var title: String {
        switch self {
        case .month: String(localized: "本月")
        case .quarter: String(localized: "本季度")
        case .year: String(localized: "本年")
        case .custom: String(localized: "自定义")
        }
    }
}

struct LedgerDateRange: Equatable, Sendable {
    let start: String
    let end: String
    let preset: LedgerDateRangePreset

    static func month(year: Int, month: Int) -> LedgerDateRange {
        let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        return period(starting: start, adding: .month, value: 1, preset: .month)
    }

    static func quarter(year: Int, quarter: Int) -> LedgerDateRange {
        let q = max(1, min(4, quarter))
        let quarterStartMonth = (q - 1) * 3 + 1
        let start = calendar.date(from: DateComponents(year: year, month: quarterStartMonth, day: 1)) ?? Date()
        return period(starting: start, adding: .month, value: 3, preset: .quarter)
    }

    static func year(year: Int) -> LedgerDateRange {
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        return period(starting: start, adding: .year, value: 1, preset: .year)
    }

    static func current(_ preset: LedgerDateRangePreset, now: Date = Date()) -> LedgerDateRange {
        let components = calendar.dateComponents([.year, .month], from: now)
        let year = components.year ?? 2000
        let month = components.month ?? 1

        switch preset {
        case .month:
            return Self.month(year: year, month: month)
        case .quarter:
            let quarterStartMonth = ((month - 1) / 3) * 3 + 1
            let start = calendar.date(from: DateComponents(year: year, month: quarterStartMonth, day: 1)) ?? now
            return period(starting: start, adding: .month, value: 3, preset: .quarter)
        case .year:
            let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? now
            return period(starting: start, adding: .year, value: 1, preset: .year)
        case .custom:
            return custom(start: now, end: now)
        }
    }

    static func custom(start: Date, end: Date) -> LedgerDateRange {
        let lower = min(start, end)
        let upper = max(start, end)
        return LedgerDateRange(start: format(lower), end: format(upper), preset: .custom)
    }

    func shifted(by delta: Int) -> LedgerDateRange {
        guard delta != 0, let startDate = Self.parse(start) else { return self }

        switch preset {
        case .month:
            let shifted = Self.calendar.date(byAdding: .month, value: delta, to: startDate) ?? startDate
            let components = Self.calendar.dateComponents([.year, .month], from: shifted)
            return Self.month(year: components.year ?? 2000, month: components.month ?? 1)
        case .quarter:
            let shifted = Self.calendar.date(byAdding: .month, value: delta * 3, to: startDate) ?? startDate
            return Self.quarter(containing: shifted)
        case .year:
            let shifted = Self.calendar.date(byAdding: .year, value: delta, to: startDate) ?? startDate
            return Self.year(containing: shifted)
        case .custom:
            return self
        }
    }

    var displayTitle: String {
        guard let startDate = Self.parse(start) else { return start }
        let components = Self.calendar.dateComponents([.year, .month], from: startDate)
        let year = components.year ?? 0
        let month = components.month ?? 1

        switch preset {
        case .month:
            return LedgerDateLabel.yearMonth(startDate)
        case .quarter:
            return String(localized: "\(year, format: .number.grouping(.never))年第\(((month - 1) / 3) + 1)季度")
        case .year:
            // A bare interpolated Int would be formatted with the locale's
            // grouping separator ("2,026年"), so the year opts out of it.
            return String(localized: "\(year, format: .number.grouping(.never))年")
        case .custom:
            return String(localized: "\(start) 至 \(end)")
        }
    }

    /// Keep the period visible in narrow navigation bars, including cross-year context.
    func toolbarTitle(relativeTo now: Date = Date()) -> String {
        let components = Self.calendar.dateComponents([.year, .month], from: startDate)
        let year = components.year ?? 0
        let month = components.month ?? 1
        let yearPrefix = year == Self.calendar.component(.year, from: now) ? "" : "\(year)/"
        switch preset {
        case .month: return yearPrefix + LedgerDateLabel.month(number: month)
        case .quarter: return "\(yearPrefix)Q\(((month - 1) / 3) + 1)"
        case .year: return String(localized: "\(year, format: .number.grouping(.never))年")
        case .custom:
            if start == end {
                return "\(yearPrefix)\(month)/\(Self.calendar.component(.day, from: startDate))"
            }
            return String(localized: "自定义")
        }
    }

    var metricScope: String {
        switch preset {
        case .month: String(localized: "月度")
        case .quarter: String(localized: "季度")
        case .year: String(localized: "年度")
        case .custom: String(localized: "范围")
        }
    }

    var startDate: Date { Self.parse(start) ?? Date() }
    var endDate: Date { Self.parse(end) ?? startDate }

    /// Days covered, both ends included.
    var dayCount: Int {
        max(1, (Self.calendar.dateComponents([.day], from: startDate, to: endDate).day ?? 0) + 1)
    }

    /// A custom range moved by its own length: 30 days back is the 30 days
    /// before. Other presets step by their period, like `shifted(by:)`.
    func shiftedBySpan(_ delta: Int) -> LedgerDateRange {
        guard preset == .custom else { return shifted(by: delta) }
        let days = dayCount * delta
        let start = Self.calendar.date(byAdding: .day, value: days, to: startDate) ?? startDate
        let end = Self.calendar.date(byAdding: .day, value: days, to: endDate) ?? endDate
        return .custom(start: start, end: end)
    }

    var queryEndExclusive: String {
        guard let endDate = Self.parse(end),
              let nextDay = Self.calendar.date(byAdding: .day, value: 1, to: endDate) else {
            return end
        }
        return Self.format(nextDay)
    }

    static func today(now: Date = Date()) -> String {
        format(now)
    }

    private static func quarter(containing date: Date) -> LedgerDateRange {
        let components = calendar.dateComponents([.year, .month], from: date)
        let month = components.month ?? 1
        let quarterStartMonth = ((month - 1) / 3) * 3 + 1
        let start = calendar.date(
            from: DateComponents(year: components.year ?? 2000, month: quarterStartMonth, day: 1)
        ) ?? date
        return period(starting: start, adding: .month, value: 3, preset: .quarter)
    }

    private static func year(containing date: Date) -> LedgerDateRange {
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? date
        return period(starting: start, adding: .year, value: 1, preset: .year)
    }

    private static func period(
        starting start: Date,
        adding component: Calendar.Component,
        value: Int,
        preset: LedgerDateRangePreset
    ) -> LedgerDateRange {
        let exclusiveEnd = calendar.date(byAdding: component, value: value, to: start) ?? start
        let inclusiveEnd = calendar.date(byAdding: .day, value: -1, to: exclusiveEnd) ?? exclusiveEnd
        return LedgerDateRange(start: format(start), end: format(inclusiveEnd), preset: preset)
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func parse(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }
}

struct HealthStatus: Decodable, Equatable {
    static let accountPeriodBalancesCapability = "account-period-balances-v1"

    let apiVersion: Int
    let capabilities: [String]

    var supportsAccountPeriodBalances: Bool {
        capabilities.contains(Self.accountPeriodBalancesCapability)
    }

    func validateForMobileClient() throws {
        guard apiVersion == 1 else {
            throw LedgerAPIError.incompatibleServer(String(localized: "服务器 API 版本不兼容（需要版本 1）"))
        }
        let available = Set(capabilities)
        guard available.contains("cookie-auth"), available.contains("full-backend") else {
            throw LedgerAPIError.incompatibleServer(String(localized: "服务器缺少 iOS 客户端所需的登录或账本能力"))
        }
    }
}

struct AuthStatus: Decodable, Equatable {
    let authenticated: Bool
    let sensitiveUnlocked: Bool
    let authDisabled: Bool
}

struct LoginRequest: Encodable {
    let password: String
}

struct PasskeyStatus: Decodable, Equatable, Sendable {
    let registered: Bool
    let count: Int
}

struct PasskeyRequestOptions: Decodable, Equatable, Sendable {
    let challenge: String
    let timeout: Int?
    let relyingPartyID: String?
    let allowCredentials: [PasskeyCredentialDescriptor]
    let userVerification: String?

    private enum CodingKeys: String, CodingKey {
        case challenge
        case timeout
        case relyingPartyID = "rpId"
        case allowCredentials
        case userVerification
    }

    init(
        challenge: String,
        timeout: Int? = nil,
        relyingPartyID: String? = nil,
        allowCredentials: [PasskeyCredentialDescriptor] = [],
        userVerification: String? = nil
    ) {
        self.challenge = challenge
        self.timeout = timeout
        self.relyingPartyID = relyingPartyID
        self.allowCredentials = allowCredentials
        self.userVerification = userVerification
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        challenge = try container.decode(String.self, forKey: .challenge)
        timeout = try container.decodeIfPresent(Int.self, forKey: .timeout)
        relyingPartyID = try container.decodeIfPresent(String.self, forKey: .relyingPartyID)
        allowCredentials = try container.decodeIfPresent([PasskeyCredentialDescriptor].self, forKey: .allowCredentials) ?? []
        userVerification = try container.decodeIfPresent(String.self, forKey: .userVerification)
    }
}

struct PasskeyCredentialDescriptor: Decodable, Equatable, Sendable {
    let type: String
    let id: String
    let transports: [String]?
}

struct PasskeyAssertion: Encodable, Equatable, Sendable {
    let id: String
    let rawID: String
    let type: String
    let response: PasskeyAssertionResponse

    private enum CodingKeys: String, CodingKey {
        case id
        case rawID = "rawId"
        case type
        case response
    }

    init(
        credentialID: Data,
        clientDataJSON: Data,
        authenticatorData: Data,
        signature: Data,
        userHandle: Data
    ) {
        let encodedCredentialID = credentialID.base64URLEncodedString()
        id = encodedCredentialID
        rawID = encodedCredentialID
        type = "public-key"
        response = PasskeyAssertionResponse(
            clientDataJSON: clientDataJSON.base64URLEncodedString(),
            authenticatorData: authenticatorData.base64URLEncodedString(),
            signature: signature.base64URLEncodedString(),
            userHandle: userHandle.isEmpty ? nil : userHandle.base64URLEncodedString()
        )
    }
}

struct PasskeyAssertionResponse: Encodable, Equatable, Sendable {
    let clientDataJSON: String
    let authenticatorData: String
    let signature: String
    let userHandle: String?
}

extension Data {
    init?(base64URLEncoded value: String) {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        self.init(base64Encoded: base64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct QuickUnlockRegisterRequest: Encodable {
    let mode: String
    let name: String
}

struct QuickUnlockCredential: Codable, Equatable, Sendable {
    let deviceID: String
    let token: String
    let expiresAt: String?

    init(deviceID: String, token: String, expiresAt: String? = nil) {
        self.deviceID = deviceID
        self.token = token
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case token
        case expiresAt
    }
}

struct QuickUnlockVerifyRequest: Encodable {
    let deviceID: String
    let token: String

    private enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case token
    }
}

struct QuickUnlockRevokeRequest: Encodable {
    let deviceID: String
    let token: String?

    init(deviceID: String, token: String? = nil) {
        self.deviceID = deviceID
        self.token = token
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case token
    }
}

struct APIErrorPayload: Decodable {
    let error: String?
}

struct LocalBootstrapPage: Decodable, Sendable {
    let bootstrap: LedgerBootstrap
    let transactionPage: LedgerTransactionPage
    /// Declared plugins that did not run; the ledger is read-only when any.
    /// Nil in a page cached by a version that did not say.
    var unsupportedPlugins: [String]? = nil
}

struct LedgerBootstrap: Decodable, Sendable {
    let start: String
    let end: String
    let summary: LedgerSummary
    let comparisons: LedgerPeriodComparisons?
    let accountBalances: [AccountBalance]
    let netWorthHistory: [LedgerNetWorthPoint]
    /// Chart-sized series across the whole ledger, independent of `start`/`end`.
    /// Empty from servers that predate it; readers fall back to
    /// `netWorthHistory`, which only covers the requested range.
    let netWorthTrend: [LedgerNetWorthPoint]
    /// Expense per calendar month, up to twelve, ending with the selected
    /// period's last month (or today's, whichever is earlier). Empty from
    /// servers that predate it, in which case the overview hides its trend.
    let monthlyExpenseTrend: [LedgerMonthlyExpensePoint]
    /// The engine's month-end estimate for the trend's last month when it
    /// holds today. Nil from servers that predate it, for ended periods, and
    /// for ledgers with under two ended months; the trend then falls back to
    /// its straight-line pace.
    let monthlyExpenseForecast: LedgerMonthlyExpenseForecast?
    let monthEndNetWorth: [LedgerNetWorthPoint]
    let netWorthWindows: LedgerNetWorthWindows?
    /// Credit-card liabilities with their bill cycle. Empty while locked and
    /// from servers that predate it.
    let creditCards: [LedgerCreditCard]
    let transactions: [LedgerTransaction]
    let reconciliationRows: [LedgerReconciliationRow]
    let accounts: [LedgerAccount]
    let commodities: [String]
    let prices: [LedgerPrice]
    let valuationCurrency: String
    /// The period's income tree and top payees, which the overview reads
    /// instead of aggregating `transactions` (a local page holds only 100).
    let incomeStatement: LedgerPeriodIncomeStatement?
    let accountStatuses: [LedgerAccountStatus]
    let sensitiveUnlocked: Bool

    private enum CodingKeys: String, CodingKey {
        case start
        case end
        case summary
        case comparisons
        case accountBalances
        case netWorthHistory
        case netWorthTrend
        case monthlyExpenseTrend
        case monthlyExpenseForecast
        case monthEndNetWorth
        case netWorthWindows
        case creditCards
        case transactions
        case reconciliationRows
        case accounts
        case commodities
        case prices
        case valuationCurrency
        case incomeStatement
        case accountStatuses
        case sensitiveUnlocked
    }

    init(
        start: String,
        end: String,
        summary: LedgerSummary,
        comparisons: LedgerPeriodComparisons? = nil,
        accountBalances: [AccountBalance],
        netWorthHistory: [LedgerNetWorthPoint] = [],
        netWorthTrend: [LedgerNetWorthPoint] = [],
        monthlyExpenseTrend: [LedgerMonthlyExpensePoint] = [],
        monthlyExpenseForecast: LedgerMonthlyExpenseForecast? = nil,
        monthEndNetWorth: [LedgerNetWorthPoint] = [],
        netWorthWindows: LedgerNetWorthWindows? = nil,
        creditCards: [LedgerCreditCard] = [],
        transactions: [LedgerTransaction],
        reconciliationRows: [LedgerReconciliationRow] = [],
        accounts: [LedgerAccount],
        commodities: [String] = [],
        prices: [LedgerPrice] = [],
        valuationCurrency: String,
        incomeStatement: LedgerPeriodIncomeStatement? = nil,
        accountStatuses: [LedgerAccountStatus] = [],
        sensitiveUnlocked: Bool
    ) {
        self.start = start
        self.end = end
        self.summary = summary
        self.comparisons = comparisons
        self.accountBalances = accountBalances
        self.netWorthHistory = netWorthHistory
        self.netWorthTrend = netWorthTrend
        self.monthlyExpenseTrend = monthlyExpenseTrend
        self.monthlyExpenseForecast = monthlyExpenseForecast
        self.monthEndNetWorth = monthEndNetWorth
        self.netWorthWindows = netWorthWindows
        self.creditCards = creditCards
        self.transactions = transactions
        self.reconciliationRows = reconciliationRows
        self.accounts = accounts
        self.commodities = commodities
        self.prices = prices
        self.valuationCurrency = valuationCurrency
        self.incomeStatement = incomeStatement
        self.accountStatuses = accountStatuses
        self.sensitiveUnlocked = sensitiveUnlocked
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(String.self, forKey: .start)
        end = try container.decode(String.self, forKey: .end)
        summary = try container.decode(LedgerSummary.self, forKey: .summary)
        comparisons = try container.decodeIfPresent(LedgerPeriodComparisons.self, forKey: .comparisons)
        accountBalances = try container.decode([AccountBalance].self, forKey: .accountBalances)
        netWorthHistory = try container.decodeIfPresent([LedgerNetWorthPoint].self, forKey: .netWorthHistory) ?? []
        netWorthTrend = try container.decodeIfPresent([LedgerNetWorthPoint].self, forKey: .netWorthTrend) ?? []
        monthlyExpenseTrend = try container.decodeIfPresent([LedgerMonthlyExpensePoint].self, forKey: .monthlyExpenseTrend) ?? []
        monthlyExpenseForecast = try container.decodeIfPresent(LedgerMonthlyExpenseForecast.self, forKey: .monthlyExpenseForecast)
        monthEndNetWorth = try container.decodeIfPresent([LedgerNetWorthPoint].self, forKey: .monthEndNetWorth) ?? []
        netWorthWindows = try container.decodeIfPresent(LedgerNetWorthWindows.self, forKey: .netWorthWindows)
        creditCards = try container.decodeIfPresent([LedgerCreditCard].self, forKey: .creditCards) ?? []
        transactions = try container.decode([LedgerTransaction].self, forKey: .transactions)
        reconciliationRows = try container.decodeIfPresent([LedgerReconciliationRow].self, forKey: .reconciliationRows) ?? []
        accounts = try container.decode([LedgerAccount].self, forKey: .accounts)
        commodities = try container.decodeIfPresent([String].self, forKey: .commodities) ?? []
        prices = try container.decodeIfPresent([LedgerPrice].self, forKey: .prices) ?? []
        valuationCurrency = try container.decode(String.self, forKey: .valuationCurrency)
        incomeStatement = try container.decodeIfPresent(LedgerPeriodIncomeStatement.self, forKey: .incomeStatement)
        accountStatuses = try container.decodeIfPresent([LedgerAccountStatus].self, forKey: .accountStatuses) ?? []
        sensitiveUnlocked = try container.decode(Bool.self, forKey: .sensitiveUnlocked)
    }
}

// MARK: - Reconciliation & Balance Assertion

struct LedgerBalanceAssertion: Codable, Equatable, Sendable {
    let date: String
    let account: String
    let amount: Int
    let currency: String
}

struct LedgerAccountStatus: Codable, Equatable, Identifiable, Sendable {
    var id: String { account }
    let account: String
    let status: String // "green" | "red" | "yellow" | "grey"
    let lastEntryDate: String?
    let lastEntryType: String?
    let assertionAmount: Int?
    let computedBalance: Int?
    /// Of the assertion above. Absent when never asserted, or from an older server.
    var assertionDate: String? = nil
    var assertionCurrency: String? = nil
    /// Transactions the latest assertion does not cover (all of them when never
    /// asserted). Absent from an older server.
    var transactionsSince: Int? = nil

    var isReconciled: Bool { status == "green" }
    var hasIssue: Bool { status == "red" }
    var needsReconciliation: Bool { status == "yellow" }
}

/// What an account's latest assertion says about its balance.
enum LedgerAssertionStanding: Equatable {
    /// The assertion does not match the book; book minus asserted, when known.
    case failed(difference: Int?, currency: String?)
    case balanced(date: String?)
    /// Transactions the latest assertion does not cover, when the server counts them.
    case unverified(count: Int?)
    case neverAsserted
}

extension LedgerAccountStatus {
    var standing: LedgerAssertionStanding {
        if hasIssue {
            let difference = assertionAmount.flatMap { asserted in computedBalance.map { $0 - asserted } }
            return .failed(difference: difference, currency: assertionCurrency)
        }
        if isReconciled { return .balanced(date: assertionDate) }
        // Only a server that counts transactions tells "never asserted" from
        // "asserted a while ago".
        if assertionDate == nil, transactionsSince != nil { return .neverAsserted }
        return .unverified(count: transactionsSince)
    }
}

struct LedgerReconciliationRow: Codable, Equatable, Identifiable, Sendable {
    var id: String { account }
    let account: String
    let alias: String?
    let label: String
    let currency: String
    let ledgerBalance: Int
    let status: String // "pending" | "asserted"
    let lastAssertion: LedgerBalanceAssertion?
    var statusError: Bool? = nil
    var snapshotStatus: LedgerAccountStatus? = nil

    var isAsserted: Bool { status == "asserted" }
    var hasSnapshotIssue: Bool { statusError == true }

    /// One classification per row, shared by the summary band, the filter tabs
    /// and the row tag. An account asserted in range whose later transactions
    /// turned it yellow still needs reconciling, so it is pending, not 已核平.
    func reconciliationState(status: LedgerAccountStatus?) -> LedgerReconciliationState {
        if status?.hasIssue == true { return .error }
        if status?.isReconciled == true { return .asserted }
        if status?.needsReconciliation == true { return .pending }
        return isAsserted ? .asserted : .pending
    }

    /// How far the row's balance can be trusted, in 账户's words.
    func standing(status: LedgerAccountStatus?) -> LedgerAssertionStanding {
        switch reconciliationState(status: status) {
        case .error: .failed(difference: assertionDifference(status: status), currency: status?.assertionCurrency ?? currency)
        case .asserted: .balanced(date: status?.assertionDate ?? lastAssertion?.date)
        case .pending: status?.standing ?? (lastAssertion == nil ? .neverAsserted : .unverified(count: nil))
        }
    }

    /// Book minus asserted amount for a failed assertion, against the balance
    /// the assertion was checked with (before its day), not the all-time one.
    func assertionDifference(status: LedgerAccountStatus?) -> Int? {
        guard let status, status.hasIssue, let assertion = status.assertionAmount else { return nil }
        return (status.computedBalance ?? ledgerBalance) - assertion
    }
}

enum LedgerReconciliationState: Equatable, Sendable {
    case error
    case asserted
    case pending
}

/// Complete bounded native account rows, not a page of transaction history.
struct LocalReconciliationSnapshot: Decodable, Sendable {
    let revision: String
    let sensitiveUnlocked: Bool
    let start: String
    let end: String
    let monthPrefix: String
    let rows: [LedgerReconciliationRow]
}

struct LedgerReconciliationResponse: Codable, Equatable, Sendable {
    let start: String
    let end: String
    let monthPrefix: String
    let rows: [LedgerReconciliationRow]
}

struct LedgerReconcileRequest: Codable, Equatable, Sendable {
    let account: String
    let actualAmount: String
    let balanceDate: String
    let adjustmentDate: String
}

struct LedgerReconciliationResult: Codable, Equatable, Sendable {
    let ok: Bool
    let ledgerBalance: Int
    let actual: Int
    let diff: Int
    let beanText: String?
}

/// The book balance a reconciliation write on `date` diffs against. A balance
/// assertion holds at the start of its day, so it excludes transactions dated
/// on or after `date`.
struct LedgerReconciliationBalance: Codable, Equatable, Sendable {
    let account: String
    let date: String
    let currency: String
    let ledgerBalance: Int
}

struct LedgerSummary: Decodable, Equatable {
    let currency: String
    let income: Int
    let expense: Int
    let net: Int
}

struct LedgerComparisonDateRange: Decodable, Equatable, Sendable {
    let start: String
    let end: String
}

struct LedgerPeriodComparison: Decodable, Equatable, Sendable {
    let currentRange: LedgerComparisonDateRange
    let baselineRange: LedgerComparisonDateRange
    let current: Int?
    let baseline: Int?
    let delta: Int?
    let percentage: Double?
}

struct LedgerMetricPeriodComparisons: Decodable, Equatable, Sendable {
    let monthOverMonth: LedgerPeriodComparison
    let yearOverYear: LedgerPeriodComparison
}

struct LedgerPeriodComparisons: Decodable, Equatable, Sendable {
    let income: LedgerMetricPeriodComparisons
    let expense: LedgerMetricPeriodComparisons
    let totalAssets: LedgerMetricPeriodComparisons?
}

struct LedgerHomeReport: Decodable, Equatable, Sendable {
    let start: String
    let end: String
    let currency: String
    let current: LedgerHomeReportPeriod
    let previous: LedgerHomeReportPeriod
    let dailyExpenseSeries: [LedgerDailyExpense]
    let generatedAt: String
}

struct LedgerHomeReportPeriod: Decodable, Equatable, Sendable {
    let kpis: LedgerHomeReportExpenseKPI
    let categorySeries: [LedgerCategorySeries]
}

struct LedgerHomeReportExpenseKPI: Decodable, Equatable, Sendable {
    let expense: Int
    let transactionCount: Int
}

struct LedgerDailyExpense: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let weekday: String
    let amount: Int
    let txCount: Int

    var id: String { date }
}

struct LedgerImportDocumentsResponse: Decodable, Equatable, Sendable {
    let documents: [LedgerImportDocument]
}

struct LedgerImportDocument: Decodable, Equatable, Identifiable, Sendable {
    let path: String?
    let name: String?
    let year: String?
    let ext: String?
    let provider: String?
    let dateStart: String?
    let dateEnd: String?
    let size: Int?
    let modTime: String

    init(
        path: String? = nil,
        name: String? = nil,
        year: String? = nil,
        ext: String? = nil,
        provider: String?,
        dateStart: String?,
        dateEnd: String?,
        size: Int? = nil,
        modTime: String
    ) {
        self.path = path
        self.name = name
        self.year = year
        self.ext = ext
        self.provider = provider
        self.dateStart = dateStart
        self.dateEnd = dateEnd
        self.size = size
        self.modTime = modTime
    }

    var id: String {
        path ?? [provider, dateStart, dateEnd, name, modTime]
            .compactMap { $0 }
            .joined(separator: ":")
    }
}

enum LedgerMetadataValue: Codable, Equatable, Sendable {
    case null
    case string(String)
    case number(Double)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        }
    }

    var stringValue: String? {
        if case let .string(val) = self { return val }
        return nil
    }
}

// MARK: - Save Confirmation

/// Where a saved change's confirmation goes. The overlay installs `handler`
/// when it appears; until then (and in the portable package, which has no
/// overlay) notices are dropped, because a confirmation shown late is worse
/// than none.
@MainActor
enum LedgerSaveNotices {
    static var handler: (@MainActor (String) -> Void)?

    static func post(_ message: String) { handler?(message) }
}

/// The SF Symbol a category account is drawn with, shared by the transaction
/// list's category chips (`TransactionVisualCategory.resolve(account:label:)`)
/// and its editors.
enum LedgerCategoryIcon {
    static func name(account: String, label: String = "") -> String {
        let displayLabel = label.isEmpty ? (account.components(separatedBy: ":").last ?? account) : label
        let lower = account.lowercased()

        if lower.hasPrefix("expenses:food") || lower.hasPrefix("expenses:dining") || lower.hasPrefix("expenses:groceries") || lower.hasPrefix("expenses:meal") { return "fork.knife" }
        if lower.hasPrefix("expenses:transport") || lower.hasPrefix("expenses:travel") || lower.hasPrefix("expenses:taxi") { return "car.fill" }
        if lower.hasPrefix("expenses:book") || lower.hasPrefix("expenses:education") || lower.hasPrefix("expenses:study") { return "book.fill" }
        if lower.hasPrefix("expenses:digital") || lower.hasPrefix("expenses:communication") || lower.hasPrefix("expenses:telecom") { return "antenna.radiowaves.left.and.right" }
        if lower.hasPrefix("expenses:shopping") || lower.hasPrefix("expenses:clothing") || lower.hasPrefix("expenses:daily") { return "bag.fill" }
        if lower.hasPrefix("expenses:entertainment") || lower.hasPrefix("expenses:game") || lower.hasPrefix("expenses:movie") { return "popcorn.fill" }
        if lower.hasPrefix("expenses:housing") || lower.hasPrefix("expenses:rent") || lower.hasPrefix("expenses:utilities") { return "house.fill" }
        if lower.hasPrefix("expenses:health") || lower.hasPrefix("expenses:medical") { return "heart.fill" }
        if lower.hasPrefix("income:salary") || lower.hasPrefix("income:wage") || lower.hasPrefix("income:bonus") { return "banknote.fill" }
        if lower.contains("fund") || lower.contains("invest") || lower.contains("stock") { return "chart.line.uptrend.xyaxis" }

        // Keyword matching on displayLabel & account
        let text = "\(displayLabel) \(account)".lowercased()
        func any(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        if any(["餐饮", "美食", "早餐", "午餐", "晚餐", "外卖", "美团", "咖啡", "超市", "买菜"]) { return "fork.knife" }
        if any(["交通", "出行", "打车", "滴滴", "地铁", "公交", "加油", "停车"]) { return "car.fill" }
        if any(["购物", "数码", "淘宝", "京东", "拼多多", "服饰", "衣服", "日用"]) { return "bag.fill" }
        if any(["娱乐", "游戏", "电影", "音乐", "会员"]) { return "popcorn.fill" }
        if any(["房租", "房贷", "水电", "燃气", "物业", "家居"]) { return "house.fill" }
        if any(["医疗", "健康", "医院", "药品"]) { return "heart.fill" }
        if any(["话费", "流量", "宽带", "云服务"]) { return "antenna.radiowaves.left.and.right" }
        if any(["学习", "图书", "书籍", "课程", "培训"]) { return "book.fill" }
        if any(["工资", "薪水", "奖金", "收入"]) { return "banknote.fill" }

        return account.hasPrefix("Income:") ? "arrow.down.left" : "cart.fill"
    }
}

struct LedgerTransaction: Codable, Identifiable, Equatable, Sendable {
    let date: String
    let payee: String
    let narration: String
    let metadata: [String: LedgerMetadataValue]?
    let tags: [String]?
    let postings: [LedgerPosting]
    let editableEntry: LedgerTransactionEntry?
    /// Native pending pages carry only the exact source-entry review condition.
    /// This never grants edit authority or reconstructs an editable draft.
    let pendingReviewFlag: Bool?
    let source: TransactionSource

    private enum CodingKeys: String, CodingKey {
        case date
        case payee
        case narration
        case metadata
        case tags
        case postings
        case editableEntry = "entry"
        case pendingReviewFlag
        case source
    }

    init(
        date: String,
        payee: String,
        narration: String,
        metadata: [String: LedgerMetadataValue]? = nil,
        tags: [String]? = nil,
        postings: [LedgerPosting],
        editableEntry: LedgerTransactionEntry? = nil,
        pendingReviewFlag: Bool? = nil,
        source: TransactionSource
    ) {
        self.date = date
        self.payee = payee
        self.narration = narration
        self.metadata = metadata
        self.tags = tags
        self.postings = postings
        self.editableEntry = editableEntry
        self.pendingReviewFlag = pendingReviewFlag
        self.source = source
    }

    var id: String {
        "\(source.gitSHA ?? "local"):\(source.file):\(source.line):\(source.hash ?? "")"
    }
}

struct LedgerPosting: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let amount: Int
    let currency: String?

    var id: String { "\(account):\(amount):\(currency ?? "")" }
}

struct TransactionSource: Codable, Equatable, Sendable {
    let file: String
    let line: Int
    let hash: String?
    let gitSHA: String?

    private enum CodingKeys: String, CodingKey {
        case file
        case line
        case hash
        case gitSHA = "gitSha"
    }

    init(file: String, line: Int, hash: String? = nil, gitSHA: String? = nil) {
        self.file = file
        self.line = line
        self.hash = hash
        self.gitSHA = gitSHA
    }
}

struct LedgerTransactionEntryPosting: Codable, Equatable, Sendable {
    let account: String
    let flag: String?
    let amount: String
    let currency: String
    let costKind: String?
    let costAmount: String?
    let costCurrency: String?
    let costSpec: String?
    let priceKind: String?
    let priceAmount: String?
    let priceCurrency: String?

    init(
        account: String,
        flag: String? = nil,
        amount: String,
        currency: String,
        costKind: String? = nil,
        costAmount: String? = nil,
        costCurrency: String? = nil,
        costSpec: String? = nil,
        priceKind: String? = nil,
        priceAmount: String? = nil,
        priceCurrency: String? = nil
    ) {
        self.account = account
        self.flag = flag
        self.amount = amount
        self.currency = currency
        self.costKind = costKind
        self.costAmount = costAmount
        self.costCurrency = costCurrency
        self.costSpec = costSpec
        self.priceKind = priceKind
        self.priceAmount = priceAmount
        self.priceCurrency = priceCurrency
    }
}

struct LedgerTransactionEntry: Codable, Equatable, Sendable {
    let kind: String
    let date: String
    let flag: String?
    let payee: String
    let narration: String
    let metadata: [String: LedgerMetadataValue]
    let tags: [String]
    let links: [String]
    let postings: [LedgerTransactionEntryPosting]
    let currency: String
    let confidence: Double
    let needsReview: Bool
    let questions: [String]

    private enum CodingKeys: String, CodingKey {
        case kind
        case date
        case flag
        case payee
        case narration
        case metadata
        case tags
        case links
        case postings
        case currency
        case confidence
        case needsReview
        case questions
    }

    init(
        date: String,
        flag: String? = nil,
        payee: String = "",
        narration: String,
        metadata: [String: LedgerMetadataValue] = [:],
        tags: [String] = [],
        links: [String] = [],
        postings: [LedgerTransactionEntryPosting]
    ) {
        kind = "transaction"
        self.date = date
        self.flag = flag
        self.payee = payee
        self.narration = narration
        self.metadata = metadata
        self.tags = tags
        self.links = links
        self.postings = postings
        currency = postings.first?.currency ?? "CNY"
        confidence = 1
        needsReview = false
        questions = []
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "transaction"
        date = try container.decode(String.self, forKey: .date)
        flag = try container.decodeIfPresent(String.self, forKey: .flag)
        // A narration-only transaction has no payee key.
        payee = try container.decodeIfPresent(String.self, forKey: .payee) ?? ""
        narration = try container.decodeIfPresent(String.self, forKey: .narration) ?? ""
        metadata = try container.decodeIfPresent([String: LedgerMetadataValue].self, forKey: .metadata) ?? [:]
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        links = try container.decodeIfPresent([String].self, forKey: .links) ?? []
        postings = try container.decode([LedgerTransactionEntryPosting].self, forKey: .postings)
        currency = try container.decodeIfPresent(String.self, forKey: .currency) ?? postings.first?.currency ?? "CNY"
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1
        needsReview = try container.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
        questions = try container.decodeIfPresent([String].self, forKey: .questions) ?? []
    }
}

struct LedgerTransactionUpdateRequest: Encodable, Equatable, Sendable {
    let source: TransactionSource
    let entry: LedgerTransactionEntry
}

struct LedgerTransactionDeleteRequest: Encodable, Equatable, Sendable {
    let source: TransactionSource
    let reason: String
}

struct LedgerTransactionTagsRequest: Encodable, Equatable, Sendable {
    let sources: [TransactionSource]
    let tags: [String]
}

enum LedgerTagValidationError: LocalizedError, Equatable {
    case empty
    case tooMany
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .empty: String(localized: "请输入至少一个标签")
        case .tooMany: String(localized: "标签总数最多 50 个")
        case let .invalid(tag): String(localized: "标签 #\(tag) 格式无效，仅支持字母、数字、下划线和连字符")
        }
    }
}

enum LedgerTagRules {
    static let maximumCount = 50
    static let maximumLength = 64

    static func normalized(_ rawValues: [String]) -> [String] {
        Array(Set(rawValues.compactMap { raw in
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while value.first == "#" {
                value.removeFirst()
            }
            return value.isEmpty ? nil : value
        }))
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func parse(_ raw: String) throws -> [String] {
        let values = normalized(raw.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，"))))
        guard !values.isEmpty else { throw LedgerTagValidationError.empty }
        guard values.count <= maximumCount else { throw LedgerTagValidationError.tooMany }
        for value in values where !isValid(value) {
            throw LedgerTagValidationError.invalid(value)
        }
        return values
    }

    static func validating(_ values: [String]) throws -> [String] {
        let normalizedValues = normalized(values)
        guard normalizedValues.count <= maximumCount else { throw LedgerTagValidationError.tooMany }
        for value in normalizedValues where !isValid(value) {
            throw LedgerTagValidationError.invalid(value)
        }
        return normalizedValues
    }

    static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= maximumLength else { return false }
        return value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
    }
}

enum TransactionTagSelectionRules {
    static let maximumCount = 200

    /// Equal counts do not imply equal user intent after asynchronous hydration.
    static func canPresentPreparedBatch(captured: Set<String>, current: Set<String>, isSelecting: Bool) -> Bool {
        isSelecting && !captured.isEmpty && captured == current
    }

    static func adding(_ candidateIDs: [String], to current: Set<String>) -> Set<String> {
        var updated = current
        for id in candidateIDs where updated.count < maximumCount {
            updated.insert(id)
        }
        return updated
    }
}

struct AccountBalance: Decodable, Equatable, Sendable {
    let account: String
    let currency: String
    let amount: Int
    let valuationCurrency: String
    let valuation: Int
    let valuationMissing: Bool?
    var openingAmount: Int? = nil
    var closingAmount: Int? = nil
    var periodChange: Int? = nil
    var openingValuation: Int? = nil
    var closingValuation: Int? = nil
    var periodValuationChange: Int? = nil
    var periodValuationMissing: Bool? = nil
    var periodAvailable: Bool? = nil
}

struct LedgerAccount: Decodable, Equatable, Sendable {
    let account: String
    let openDate: String
    let closeDate: String?
    let currency: String
    let alias: String?
    let label: String
    let group: String
    let active: Bool
    var metadata: Metadata? = nil

    /// The symbol picked for a category (`icon` metadata on its `open`).
    var icon: String? { metadata?.icon }

    /// The metadata the app reads. A ledger can hold any value under these
    /// keys, so one of another type is ignored rather than failing the read.
    struct Metadata: Decodable, Equatable, Sendable {
        let icon: String?

        init(icon: String?) { self.icon = icon }

        private enum CodingKeys: String, CodingKey { case icon }

        init(from decoder: any Decoder) throws {
            icon = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .icon)
        }
    }
}

/// A partial ascending history window plus complete account balances/count.
/// Never use detail.rows alone to build a whole-period balance chart.
enum LedgerAccountPageOrder: String, Sendable { case asc, desc }

struct LedgerAccountPage: Decodable, Sendable {
    let revision: String
    let sensitiveUnlocked: Bool
    let detail: LedgerAccountDetail
    let rowCount: Int
    let nextCursor: String?
}

struct LedgerAccountDetail: Decodable, Equatable, Sendable {
    let account: String
    let label: String
    let alias: String?
    let group: String
    let active: Bool
    let currency: String
    let currentBalance: Int
    let rows: [LedgerAccountDetailRow]
    var start: String? = nil
    var end: String? = nil
    var openingBalance: Int? = nil
    var closingBalance: Int? = nil
    var periodChange: Int? = nil
    /// Absent from an older server, and for a parent account asserted over its children.
    var assertions: LedgerAccountAssertions? = nil
}

/// A balance assertion with the book balance before its day.
struct LedgerCheckedAssertion: Decodable, Equatable, Sendable {
    let date: String
    let amount: Int
    let computedBalance: Int

    var holds: Bool { amount == computedBalance }
    /// Book minus asserted.
    var difference: Int { computedBalance - amount }
}

/// The period's closing balance split at its latest assertion:
/// `latest.computedBalance + changeSince` is the closing balance.
struct LedgerAccountAssertions: Decodable, Equatable, Sendable {
    /// Newest first, within the period or on the day after it.
    let rows: [LedgerCheckedAssertion]
    /// The newest up to the period's end, possibly from before the period.
    let latest: LedgerCheckedAssertion?
    let transactionsSince: Int
    let changeSince: Int
    /// A later assertion that holds, and so vouches for the whole period.
    var coveredBy: LedgerCheckedAssertion? = nil

    /// Nothing in the period is left to verify.
    var isSettled: Bool { coveredBy != nil || (latest?.holds == true && transactionsSince == 0) }
}

struct LedgerAccountDetailRow: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let payee: String
    let narration: String
    let change: Int
    let balance: Int
    let transaction: LedgerTransaction

    var id: String { transaction.id }

    private enum CodingKeys: String, CodingKey {
        case date
        case payee
        case narration
        case change
        case balance
        case transaction = "txn"
    }
}

enum LedgerAccountHistoryEntry: Equatable, Sendable {
    case day(date: String, rows: [LedgerAccountDetailRow])
    case assertion(LedgerCheckedAssertion)
}

struct LedgerAccountBalanceTrendPoint: Equatable, Identifiable, Sendable {
    let date: String
    let balance: Int

    var id: String { "\(date):\(balance)" }
}

/// Which part of a balance line an assertion vouches for.
struct LedgerAssertedTrend: Equatable {
    /// The last point the assertion covers; later ones are not verified. Nil
    /// when the whole line reads the same.
    let lastVerifiedIndex: Int?
    /// The assertion, when it falls within the line.
    let markerDate: String?

    init(points: [LedgerAccountBalanceTrendPoint], assertions: LedgerAccountAssertions?) {
        guard let assertions, assertions.coveredBy == nil, let latest = assertions.latest, let first = points.first,
              // After a failed one, only an earlier one that held says anything.
              let held = latest.holds ? latest : assertions.rows.first(where: \.holds) else {
            lastVerifiedIndex = nil
            markerDate = nil
            return
        }
        // An assertion holds at the start of its day.
        let covered = points.lastIndex { $0.date < held.date }
        let open = latest.holds ? assertions.transactionsSince > 0 : true
        lastVerifiedIndex = open ? (covered ?? 0) : nil
        markerDate = held.date > first.date && covered != nil ? held.date : nil
    }
}

extension LedgerAccountDetail {
    func hasPeriodBalances(start: String, end: String) -> Bool {
        self.start == start && self.end == end && openingBalance != nil && closingBalance != nil && periodChange != nil
    }

    func filteredForLegacyServer(start: String, endExclusive: String) -> LedgerAccountDetail {
        let orderedRows = rows.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.date == rhs.element.date {
                    return lhs.offset < rhs.offset
                }
                return lhs.element.date < rhs.element.date
            }
            .map { $0.element }
        let periodRows = orderedRows.filter { $0.date >= start && $0.date < endExclusive }
        let opening = orderedRows.last(where: { $0.date < start })?.balance
            ?? periodRows.first.map { $0.balance - $0.change }
            ?? (orderedRows.isEmpty ? currentBalance : 0)
        let closing = periodRows.last?.balance ?? opening

        return LedgerAccountDetail(
            account: account,
            label: label,
            alias: alias,
            group: group,
            active: active,
            currency: currency,
            currentBalance: currentBalance,
            rows: periodRows,
            start: start,
            end: endExclusive,
            openingBalance: opening,
            closingBalance: closing,
            periodChange: closing - opening
        )
    }

    /// The days of the account's history, newest first, with each assertion
    /// placed below the transactions it does not cover. With `complete` false
    /// (more pages to load), assertions older than every loaded row wait.
    static func history(rows: [LedgerAccountDetailRow], assertions: [LedgerCheckedAssertion],
                        complete: Bool) -> [LedgerAccountHistoryEntry] {
        var entries: [LedgerAccountHistoryEntry] = []
        var pending = assertions[...]
        for row in rows {
            while let assertion = pending.first, row.date < assertion.date {
                entries.append(.assertion(assertion))
                pending.removeFirst()
            }
            if case .day(let date, let dayRows)? = entries.last, date == row.date {
                entries[entries.count - 1] = .day(date: date, rows: dayRows + [row])
            } else {
                entries.append(.day(date: row.date, rows: [row]))
            }
        }
        if complete { entries.append(contentsOf: pending.map(LedgerAccountHistoryEntry.assertion)) }
        return entries
    }

    var balanceTrend: [LedgerAccountBalanceTrendPoint] {
        var closingBalanceByDate: [String: Int] = [:]
        for row in rows {
            closingBalanceByDate[row.date] = row.balance
        }
        return closingBalanceByDate
            .map { LedgerAccountBalanceTrendPoint(date: $0.key, balance: $0.value) }
            .sorted { $0.date < $1.date }
    }

    func balanceTrend(maxPoints: Int) -> [LedgerAccountBalanceTrendPoint] {
        Self.downsampledBalanceTrend(balanceTrend, maxPoints: maxPoints)
    }

    func balanceTrend(in range: LedgerDateRange, maxPoints: Int) -> [LedgerAccountBalanceTrendPoint] {
        let opening = openingBalance ?? rows.first.map { $0.balance - $0.change } ?? currentBalance
        let closing = closingBalance ?? rows.last?.balance ?? opening
        var points = [LedgerAccountBalanceTrendPoint(date: range.start, balance: opening)]
        points.append(contentsOf: balanceTrend)
        let closingPoint = LedgerAccountBalanceTrendPoint(date: range.end, balance: closing)
        if points.last != closingPoint {
            points.append(closingPoint)
        }
        return Self.downsampledBalanceTrend(points, maxPoints: maxPoints)
    }

    static func downsampledBalanceTrend(
        _ points: [LedgerAccountBalanceTrendPoint],
        maxPoints: Int
    ) -> [LedgerAccountBalanceTrendPoint] {
        guard points.count > maxPoints else { return points }
        guard maxPoints >= 2, let first = points.first, let last = points.last else {
            return Array(points.prefix(max(0, maxPoints)))
        }
        if maxPoints == 2 { return [first, last] }
        if maxPoints == 3 { return [first, points[points.count / 2], last] }

        let interior = Array(points.dropFirst().dropLast())
        let bucketCount = max(1, (maxPoints - 2) / 2)
        let bucketSize = Int(ceil(Double(interior.count) / Double(bucketCount)))
        var sampled = [first]

        for lowerBound in stride(from: 0, to: interior.count, by: bucketSize) {
            let upperBound = min(lowerBound + bucketSize, interior.count)
            let bucket = interior[lowerBound..<upperBound]
            guard let minimum = bucket.min(by: { $0.balance < $1.balance }),
                  let maximum = bucket.max(by: { $0.balance < $1.balance }) else { continue }
            sampled.append(minimum)
            if maximum.id != minimum.id {
                sampled.append(maximum)
            }
        }

        sampled.append(last)
        return sampled.sorted { $0.date < $1.date }
    }
}

struct LedgerIncomeExpenseAnalysis: Equatable, Sendable {
    let dashboard: LedgerDashboard
    let statement: LedgerIncomeStatement
}

enum LedgerAnalysisResourceKind: Equatable, Sendable {
    case incomeExpense
    case investments
}

enum LedgerAnalysisResource: Equatable, Sendable {
    case incomeExpense(LedgerIncomeExpenseAnalysis)
    case investments(LedgerInvestmentSummary)
}

struct LedgerChartAxisPoint: Equatable, Sendable {
    let label: String
    let shortLabel: String
    let position: Double
}

struct LedgerChartAxis: Equatable, Sendable {
    let points: [LedgerChartAxisPoint]
    let usesTimeScale: Bool

    init(labels: [String], referenceLabel: String? = nil) {
        let reference = referenceLabel.flatMap { Self.explicitDate(from: $0) }
        var inferredYear = reference.map { Self.calendar.component(.year, from: $0) }
        var previousMonthDay: Int?
        var parsed: [(date: Date, shortLabel: String)] = []

        for label in labels {
            guard var value = Self.parsedLabel(label, inferredYear: inferredYear) else {
                points = labels.enumerated().map {
                    LedgerChartAxisPoint(label: $0.element, shortLabel: $0.element, position: Double($0.offset))
                }
                usesTimeScale = false
                return
            }

            if !value.hasExplicitYear,
               let previousMonthDay,
               value.monthDay < previousMonthDay,
               let year = inferredYear,
               let rolled = Self.parsedLabel(label, inferredYear: year + 1) {
                inferredYear = year + 1
                value = rolled
            }
            if value.hasExplicitYear {
                inferredYear = Self.calendar.component(.year, from: value.date)
            }
            previousMonthDay = value.monthDay
            parsed.append((value.date, value.shortLabel))
        }

        points = zip(labels, parsed).map { label, value in
            LedgerChartAxisPoint(
                label: label,
                shortLabel: value.shortLabel,
                position: value.date.timeIntervalSince1970
            )
        }
        usesTimeScale = !points.isEmpty
    }

    var domain: ClosedRange<Double> {
        guard let lower = points.map(\.position).min(),
              let upper = points.map(\.position).max() else {
            return 0...1
        }
        if lower == upper {
            let padding = usesTimeScale ? 12 * 60 * 60 : 0.5
            return (lower - padding)...(upper + padding)
        }
        let padding = usesTimeScale ? max((upper - lower) * 0.05, 12 * 60 * 60) : 0.5
        return (lower - padding)...(upper + padding)
    }

    func position(at index: Int) -> Double {
        points.indices.contains(index) ? points[index].position : Double(index)
    }

    func nearestIndex(to position: Double) -> Int? {
        points.indices.min { left, right in
            abs(points[left].position - position) < abs(points[right].position - position)
        }
    }

    func shortLabel(nearestTo position: Double) -> String {
        nearestIndex(to: position).map { points[$0].shortLabel } ?? ""
    }

    func tickPositions(maxCount: Int) -> [Double] {
        guard maxCount > 0, !points.isEmpty else { return [] }
        guard points.count > maxCount, maxCount > 1 else {
            return points.prefix(maxCount).map(\.position)
        }
        let last = Double(points.count - 1)
        return (0..<maxCount).map { offset in
            let index = Int((Double(offset) * last / Double(maxCount - 1)).rounded())
            return points[index].position
        }
    }

    private struct ParsedLabel {
        let date: Date
        let shortLabel: String
        let monthDay: Int
        let hasExplicitYear: Bool
    }

    private static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return value
    }

    private static func explicitDate(from label: String) -> Date? {
        let first = label.split(separator: "~", maxSplits: 1).first.map(String.init) ?? label
        let parts = first.split(separator: "-").map(String.init)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func parsedLabel(_ label: String, inferredYear: Int?) -> ParsedLabel? {
        let first = label.split(separator: "~", maxSplits: 1).first.map(String.init) ?? label

        if let quarterMarker = first.range(of: "-Q"),
           let year = Int(first[..<quarterMarker.lowerBound]),
           let quarter = Int(first[quarterMarker.upperBound...]),
           (1...4).contains(quarter) {
            let month = (quarter - 1) * 3 + 1
            return makeParsed(year: year, month: month, day: 1, shortLabel: "Q\(quarter)", explicitYear: true)
        }

        let parts = first.split(separator: "-").compactMap { Int($0) }
        switch parts.count {
        case 3:
            return makeParsed(
                year: parts[0],
                month: parts[1],
                day: parts[2],
                shortLabel: "\(parts[1])/\(parts[2])",
                explicitYear: true
            )
        case 2 where first.split(separator: "-").first?.count == 4:
            return makeParsed(
                year: parts[0],
                month: parts[1],
                day: 1,
                shortLabel: LedgerDateLabel.month(number: parts[1]),
                explicitYear: true
            )
        case 2:
            guard let inferredYear else { return nil }
            return makeParsed(
                year: inferredYear,
                month: parts[0],
                day: parts[1],
                shortLabel: "\(parts[0])/\(parts[1])",
                explicitYear: false
            )
        case 1:
            guard let inferredYear, (1...12).contains(parts[0]) else { return nil }
            return makeParsed(
                year: inferredYear,
                month: parts[0],
                day: 1,
                shortLabel: LedgerDateLabel.month(number: parts[0]),
                explicitYear: false
            )
        default:
            return nil
        }
    }

    private static func makeParsed(
        year: Int,
        month: Int,
        day: Int,
        shortLabel: String,
        explicitYear: Bool
    ) -> ParsedLabel? {
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.year, from: date) == year,
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else {
            return nil
        }
        return ParsedLabel(
            date: date,
            shortLabel: shortLabel,
            monthDay: month * 100 + day,
            hasExplicitYear: explicitYear
        )
    }
}

struct LedgerDashboard: Decodable, Equatable, Sendable {
    let start: String
    let end: String
    let currency: String
    let kpis: LedgerDashboardKPI
    let netWorthSeries: [LedgerNetWorthPoint]
    let cashflowSeries: [LedgerCashflowPoint]
    let categorySeries: [LedgerCategorySeries]
    let topPayees: [LedgerPayeeAnalytics]
    let topPaymentAccounts: [LedgerAccountAnalytics]
    let anomalies: [LedgerDashboardAnomaly]

    init(
        start: String,
        end: String,
        currency: String,
        kpis: LedgerDashboardKPI,
        netWorthSeries: [LedgerNetWorthPoint],
        cashflowSeries: [LedgerCashflowPoint],
        categorySeries: [LedgerCategorySeries],
        topPayees: [LedgerPayeeAnalytics],
        topPaymentAccounts: [LedgerAccountAnalytics],
        anomalies: [LedgerDashboardAnomaly]
    ) {
        self.start = start
        self.end = end
        self.currency = currency
        self.kpis = kpis
        self.netWorthSeries = netWorthSeries
        self.cashflowSeries = cashflowSeries
        self.categorySeries = categorySeries
        self.topPayees = topPayees
        self.topPaymentAccounts = topPaymentAccounts
        self.anomalies = anomalies
    }
}

struct LedgerDashboardKPI: Decodable, Equatable, Sendable {
    let assets: Int
    let liabilities: Int
    let netWorth: Int
    let income: Int
    let expense: Int
    let net: Int
    let savingsRate: Double?
}

struct LedgerNetWorthPoint: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let assets: Int
    let liabilities: Int
    let netWorth: Int
    var id: String { date }
}

struct LedgerNetWorthDelta: Decodable, Equatable, Sendable {
    let baseline: LedgerNetWorthPoint?
    let change: Int?
    let changeRatio: Double?
}

struct LedgerNetWorthWindows: Decodable, Equatable, Sendable {
    let latest: LedgerNetWorthPoint?
    let previousMonthEnd: LedgerNetWorthPoint?
    let monthChange: Int?
    let sixMonth: LedgerNetWorthDelta
    let twelveMonth: LedgerNetWorthDelta
}

/// Windows offered by the accounts net-worth chart. They cut the ledger's own
/// net-worth history rather than the page's selected period, so the curve keeps
/// a shape of its own no matter which month the header is showing.
enum NetWorthTrendRange: String, CaseIterable, Identifiable {
    case oneMonth, threeMonths, sixMonths, yearToDate, oneYear, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneMonth: String(localized: "1月")
        case .threeMonths: String(localized: "3月")
        case .sixMonths: String(localized: "6月")
        case .yearToDate: String(localized: "今年")
        case .oneYear: String(localized: "1年")
        case .all: String(localized: "全部")
        }
    }

    /// Trailing window width in months. `nil` for the windows bounded by the
    /// calendar year (`今年`) or by the ledger itself (`全部`).
    private var monthsBack: Int? {
        switch self {
        case .oneMonth: 1
        case .threeMonths: 3
        case .sixMonths: 6
        case .oneYear: 12
        case .yearToDate, .all: nil
        }
    }

    /// Points a window may draw. A one-month window is read day by day; wider
    /// windows are read as a shape, so they thin the series instead of folding
    /// it into a dense ribbon.
    var pointBudget: Int {
        switch self {
        case .oneMonth: 64
        case .threeMonths: 64
        case .sixMonths: 56
        case .yearToDate: 48
        case .oneYear: 48
        case .all: 40
        }
    }

    /// Filters a date-sorted series relative to the *last* point's date, not
    /// today, so a ledger that stops last month still draws a full window.
    /// Always returns at least two points (when available) so a line can be drawn.
    func filter(_ points: [LedgerNetWorthPoint]) -> [LedgerNetWorthPoint] {
        guard self != .all, let last = points.last else { return points }
        let cutoff: String
        if self == .yearToDate {
            cutoff = String(last.date.prefix(4)) + "-01-01"
        } else {
            guard let lastDate = LedgerDateRange.parse(last.date) else { return points }
            let start = LedgerDateRange.calendar.date(byAdding: .month, value: -(monthsBack ?? 12), to: lastDate) ?? lastDate
            cutoff = LedgerDateRange.format(start)
        }
        let filtered = points.filter { $0.date >= cutoff }
        return filtered.count >= 2 ? filtered : Array(points.suffix(2))
    }

    /// The window's points, thinned to `pointBudget` for the chart.
    func series(_ points: [LedgerNetWorthPoint]) -> [LedgerNetWorthPoint] {
        LedgerNetWorthPoint.sampled(filter(points), maxPoints: pointBudget)
    }
}

extension LedgerNetWorthPoint {
    /// Evenly thins a date-ascending series, always keeping the first and last
    /// point and never averaging: every point returned is a real ledger closing
    /// value, so the curve cannot invent a high or a low.
    static func sampled(_ points: [LedgerNetWorthPoint], maxPoints: Int) -> [LedgerNetWorthPoint] {
        guard maxPoints >= 2, points.count > maxPoints else { return points }
        let interiorCount = points.count - 2
        let slots = maxPoints - 2
        var sampled: [LedgerNetWorthPoint] = [points[0]]
        var previous = 0
        for slot in stride(from: 1, through: slots, by: 1) {
            let position = Int((Double(slot) * Double(interiorCount) / Double(slots + 1)).rounded())
            let index = min(max(1 + position, previous + 1), points.count - 2)
            guard index > previous else { continue }
            sampled.append(points[index])
            previous = index
        }
        sampled.append(points[points.count - 1])
        return sampled
    }
}

extension LedgerBootstrap {
    /// Net-worth history for the accounts chart. The whole-ledger series wins
    /// when the payload carries one; it is cut at `endExclusive` so the curve
    /// finishes on the closing figure the page shows for its period. Servers
    /// that predate the series answer with the range-scoped history, which is
    /// already cut and is used as-is.
    func netWorthTrendHistory(before endExclusive: String) -> [LedgerNetWorthPoint] {
        let sorted = (netWorthTrend.isEmpty ? netWorthHistory : netWorthTrend)
            .sorted { $0.date < $1.date }
        guard !netWorthTrend.isEmpty else { return sorted }
        let scoped = sorted.filter { $0.date < endExclusive }
        return scoped.count >= 2 ? scoped : sorted
    }
}

/// One day's spending: the expense rows' presentation totals (what the
/// list's day header shows, no FX conversion) and how many rows that is.
struct LedgerDayExpense: Equatable, Sendable {
    var expense: Int
    var count: Int
}

struct LedgerMonthlyExpensePoint: Decodable, Equatable, Identifiable, Sendable {
    /// "YYYY-MM"
    let month: String
    let expense: Int
    var id: String { month }
}

/// The engine's estimate of where the month in progress ends
/// (server/internal/app/expense_forecast.go). Recurring payments already made
/// and large one-off purchases are counted once rather than run forward at
/// the month's pace; planned expenses not yet recorded are added.
struct LedgerMonthlyExpenseForecast: Decodable, Equatable, Sendable {
    struct Planned: Decodable, Equatable, Sendable {
        let date: String
        let label: String
        let amount: Int
    }

    /// "YYYY-MM"
    let month: String
    let day: Int
    let days: Int
    let spent: Int
    let projected: Int
    let oneOff: Int
    let oneOffCount: Int
    let recurringRemaining: Int
    let planned: [Planned]
    let dailyRate: Int

    private enum CodingKeys: String, CodingKey {
        case month, day, days, spent, projected, oneOff, oneOffCount, recurringRemaining, planned, dailyRate
    }

    init(month: String, day: Int, days: Int, spent: Int, projected: Int, oneOff: Int = 0, oneOffCount: Int = 0,
         recurringRemaining: Int = 0, planned: [Planned] = [], dailyRate: Int = 0) {
        self.month = month
        self.day = day
        self.days = days
        self.spent = spent
        self.projected = projected
        self.oneOff = oneOff
        self.oneOffCount = oneOffCount
        self.recurringRemaining = recurringRemaining
        self.planned = planned
        self.dailyRate = dailyRate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        month = try container.decode(String.self, forKey: .month)
        day = try container.decode(Int.self, forKey: .day)
        days = try container.decode(Int.self, forKey: .days)
        spent = try container.decode(Int.self, forKey: .spent)
        projected = try container.decode(Int.self, forKey: .projected)
        oneOff = try container.decodeIfPresent(Int.self, forKey: .oneOff) ?? 0
        oneOffCount = try container.decodeIfPresent(Int.self, forKey: .oneOffCount) ?? 0
        recurringRemaining = try container.decodeIfPresent(Int.self, forKey: .recurringRemaining) ?? 0
        planned = try container.decodeIfPresent([Planned].self, forKey: .planned) ?? []
        dailyRate = try container.decodeIfPresent(Int.self, forKey: .dailyRate) ?? 0
    }

    var plannedTotal: Int { planned.reduce(0) { $0 + $1.amount } }
}

/// The overview's monthly spending bars: one window of months, the average of
/// the months that have ended, and an estimate for the month in progress.
struct OverviewExpenseTrend: Equatable {
    struct Bar: Equatable, Identifiable {
        let year: Int
        let month: Int
        let expense: Int
        /// Month-end estimate. Only the month in progress has one: the
        /// engine's forecast when it sent one, otherwise spend so far run to
        /// the month's end at its daily average, once enough of the month has
        /// passed for that average to mean something.
        let projected: Int?
        var id: Int { year * 100 + month }
    }

    struct Progress: Equatable {
        let day: Int
        let days: Int
    }

    /// Windows the chart offers, in months.
    static let windows = [6, 12]
    /// Before this many days the daily average is one or two purchases, so the
    /// month in progress shows its spend so far without an estimate.
    static let minimumProjectionDays = 5

    let bars: [Bar]
    /// Mean of the ended months in the window; nil when none has ended.
    let average: Int?
    /// Set when the last bar is the calendar month holding `today`.
    let progress: Progress?
    /// The engine's forecast behind the last bar's estimate, when it is the
    /// month in progress.
    let forecast: LedgerMonthlyExpenseForecast?

    /// Nil when the ledger has fewer than two months: one bar is not a trend.
    init?(
        points: [LedgerMonthlyExpensePoint],
        months: Int,
        today: Date,
        forecast: LedgerMonthlyExpenseForecast? = nil,
        calendar: Calendar = LedgerDateRange.calendar
    ) {
        let parsed = points.suffix(max(months, 2)).compactMap { point -> (Int, Int, Int)? in
            let parts = point.month.split(separator: "-")
            guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else { return nil }
            return (year, month, point.expense)
        }
        guard parsed.count >= 2, let last = parsed.last else { return nil }
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        var progress: Progress?
        if now.year == last.0, now.month == last.1, let day = now.day,
           let days = calendar.range(of: .day, in: .month, for: today)?.count {
            progress = Progress(day: day, days: days)
        }
        let lastMonth = String(format: "%04d-%02d", last.0, last.1)
        let forecast = progress != nil && forecast?.month == lastMonth ? forecast : nil
        bars = parsed.enumerated().map { index, item in
            var projected: Int?
            if index == parsed.count - 1, let progress, progress.day < progress.days {
                if let forecast {
                    projected = forecast.projected
                } else if progress.day >= Self.minimumProjectionDays {
                    projected = Int((Double(item.2) / Double(progress.day) * Double(progress.days)).rounded())
                }
            }
            return Bar(year: item.0, month: item.1, expense: item.2, projected: projected)
        }
        let ended = progress == nil ? bars : Array(bars.dropLast())
        average = ended.isEmpty ? nil : Int((Double(ended.reduce(0) { $0 + $1.expense }) / Double(ended.count)).rounded())
        self.progress = progress
        self.forecast = forecast
    }

    /// The tallest thing the chart draws, so bars, estimate, and average share one scale.
    var scaleMaximum: Int {
        max(1, bars.map { max($0.expense, $0.projected ?? 0) }.max() ?? 0, average ?? 0)
    }

    /// Relative change of a bar against the average: the estimate for the month
    /// in progress, the total for an ended month. Nil without a comparison.
    func change(of bar: Bar) -> Double? {
        guard let average, average > 0 else { return nil }
        let isInProgress = progress != nil && bar == bars.last
        guard let value = isInProgress ? bar.projected : bar.expense else { return nil }
        return Double(value - average) / Double(average)
    }
}

struct LedgerCashflowPoint: Decodable, Equatable, Identifiable, Sendable {
    let month: String
    let income: Int
    let expense: Int
    let net: Int
    var id: String { month }
}

struct LedgerSeriesPoint: Decodable, Equatable, Identifiable, Sendable {
    let month: String
    let value: Int
    var id: String { month }
}

struct LedgerCategorySeries: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let alias: String?
    let label: String
    let total: Int
    let values: [LedgerSeriesPoint]
    var id: String { account }
}

struct LedgerPayeeAnalytics: Decodable, Equatable, Identifiable, Sendable {
    let payee: String
    let amount: Int
    let txCount: Int
    var id: String { payee }
}

struct LedgerAccountAnalytics: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let alias: String?
    let label: String
    let amount: Int
    let txCount: Int
    var id: String { account }
}

struct LedgerDashboardAnomaly: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let payee: String
    let narration: String
    let account: String
    let amount: Int
    let source: String
    var id: String { "\(date):\(source):\(account)" }
}

struct LedgerIncomeStatement: Decodable, Equatable, Sendable {
    let start: String
    let end: String
    let income: [LedgerIncomeNode]
    let expense: [LedgerIncomeNode]
    let totalIncome: Int
    let totalExpense: Int
    let expenseAnalytics: [LedgerExpenseCategoryAnalytics]
    let topPayees: [LedgerPayeeAnalytics]
    let topPaymentAccounts: [LedgerAccountAnalytics]
    let netIncome: Int
    let valuationCurrency: String

    private enum CodingKeys: String, CodingKey {
        case start
        case end
        case income
        case expense
        case totalIncome
        case totalExpense
        case expenseAnalytics
        case topPayees
        case topPaymentAccounts
        case netIncome
        case valuationCurrency
    }

    init(
        start: String,
        end: String,
        income: [LedgerIncomeNode],
        expense: [LedgerIncomeNode],
        totalIncome: Int,
        totalExpense: Int,
        expenseAnalytics: [LedgerExpenseCategoryAnalytics] = [],
        topPayees: [LedgerPayeeAnalytics] = [],
        topPaymentAccounts: [LedgerAccountAnalytics] = [],
        netIncome: Int,
        valuationCurrency: String
    ) {
        self.start = start
        self.end = end
        self.income = income
        self.expense = expense
        self.totalIncome = totalIncome
        self.totalExpense = totalExpense
        self.expenseAnalytics = expenseAnalytics
        self.topPayees = topPayees
        self.topPaymentAccounts = topPaymentAccounts
        self.netIncome = netIncome
        self.valuationCurrency = valuationCurrency
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(String.self, forKey: .start)
        end = try container.decode(String.self, forKey: .end)
        income = try container.decode([LedgerIncomeNode].self, forKey: .income)
        expense = try container.decode([LedgerIncomeNode].self, forKey: .expense)
        totalIncome = try container.decode(Int.self, forKey: .totalIncome)
        totalExpense = try container.decode(Int.self, forKey: .totalExpense)
        expenseAnalytics = try container.decodeIfPresent([LedgerExpenseCategoryAnalytics].self, forKey: .expenseAnalytics) ?? []
        topPayees = try container.decodeIfPresent([LedgerPayeeAnalytics].self, forKey: .topPayees) ?? []
        topPaymentAccounts = try container.decodeIfPresent([LedgerAccountAnalytics].self, forKey: .topPaymentAccounts) ?? []
        netIncome = try container.decode(Int.self, forKey: .netIncome)
        valuationCurrency = try container.decode(String.self, forKey: .valuationCurrency)
    }
}

struct LedgerExpenseCategoryAnalytics: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let alias: String?
    let label: String
    let amount: Int
    let txCount: Int
    let share: Double?
    let previousAmount: Int
    let changeRatio: Double?
    let topPayees: [LedgerPayeeAnalytics]

    var id: String { account }
}

struct LedgerIncomeNode: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let alias: String?
    let label: String
    let amount: Int
    let children: [LedgerIncomeNode]
    let depth: Int
    let txCount: Int
    var id: String { account }
}

/// One credit card as the bootstrap reports it. `outstanding` is the amount
/// owed in the valuation currency (an overpaid card reads 0); the statement
/// and due dates belong to the bill cycle that contains today.
struct LedgerCreditCard: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let alias: String?
    let label: String
    let outstanding: Int
    let periodSpend: Int
    let billCycleSpend: Int
    let statementDate: String
    let dueDate: String
    var id: String { account }
}

/// The part of the bootstrap's `incomeStatement` the overview reads. It has no
/// range of its own (the bootstrap's applies), so it cannot be decoded as a
/// `LedgerIncomeStatement`. The income tree is empty while locked.
struct LedgerPeriodIncomeStatement: Decodable, Equatable, Sendable {
    let income: [LedgerIncomeNode]
    let totalIncome: Int
    let topPayees: [LedgerPayeeAnalytics]

    private enum CodingKeys: String, CodingKey {
        case income
        case totalIncome
        case topPayees
    }

    init(income: [LedgerIncomeNode] = [], totalIncome: Int = 0, topPayees: [LedgerPayeeAnalytics] = []) {
        self.income = income
        self.totalIncome = totalIncome
        self.topPayees = topPayees
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        income = try container.decodeIfPresent([LedgerIncomeNode].self, forKey: .income) ?? []
        totalIncome = try container.decodeIfPresent(Int.self, forKey: .totalIncome) ?? 0
        topPayees = try container.decodeIfPresent([LedgerPayeeAnalytics].self, forKey: .topPayees) ?? []
    }
}

struct LedgerInvestmentSummary: Decodable, Equatable, Sendable {
    let totalMarketValueCny: Int
    let realizedPnlCny: Int?
    let holdings: [LedgerInvestmentHolding]
    let positions: [LedgerInvestmentPosition]
    let updatedAt: String?

    private enum CodingKeys: String, CodingKey {
        case totalMarketValueCny
        case realizedPnlCny
        case holdings
        case positions
        case updatedAt
    }

    init(
        totalMarketValueCny: Int,
        realizedPnlCny: Int?,
        holdings: [LedgerInvestmentHolding],
        positions: [LedgerInvestmentPosition],
        updatedAt: String?
    ) {
        self.totalMarketValueCny = totalMarketValueCny
        self.realizedPnlCny = realizedPnlCny
        self.holdings = holdings
        self.positions = positions
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalMarketValueCny = try container.decode(Int.self, forKey: .totalMarketValueCny)
        realizedPnlCny = try container.decodeIfPresent(Int.self, forKey: .realizedPnlCny)
        holdings = try container.decodeIfPresent([LedgerInvestmentHolding].self, forKey: .holdings) ?? []
        positions = try container.decodeIfPresent([LedgerInvestmentPosition].self, forKey: .positions) ?? []
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

struct LedgerInvestmentHolding: Decodable, Equatable, Identifiable, Sendable {
    let commodity: String
    let commodityName: String
    let totalQuantity: Double
    let averageCost: Double?
    let totalCostValueCny: Int?
    let totalMarketValueCny: Int?
    let accountCount: Int
    let realizedPnlCny: Int?
    var id: String { commodity }
}

struct LedgerInvestmentPosition: Decodable, Equatable, Identifiable, Sendable {
    let account: String
    let accountLabel: String
    let commodity: String
    let commodityName: String
    let quantity: Double
    let costValueCny: Int?
    let marketValueCny: Int?
    let realizedPnlCny: Int?
    var id: String { "\(account):\(commodity)" }
}

enum TransactionKind: Equatable {
    case expense
    case income
    case transfer
}

enum TransactionKindFilter: String, CaseIterable, Equatable, Identifiable, Sendable {
    case all
    case expense
    case income
    case transfer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .expense: String(localized: "支出")
        case .income: String(localized: "收入")
        case .transfer: String(localized: "转账")
        }
    }
}

struct LedgerTransactionFilter: Equatable, Sendable {
    var query = ""
    var kind = TransactionKindFilter.all
    var account: String?
    var tags: Set<String> = []

    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || kind != .all
            || account != nil
            || !tags.isEmpty
    }

    func matches(_ transaction: LedgerTransaction) -> Bool {
        // `TransactionPresentation` walks every posting, so only build it when a
        // kind filter is actually active. The common `.all` case used to pay for
        // it and throw it away, on every pass over the list.
        if kind != .all {
            let presentation = TransactionPresentation(transaction: transaction)
            switch kind {
            case .all:
                break
            case .expense where presentation.kind != .expense:
                return false
            case .income where presentation.kind != .income:
                return false
            case .transfer where presentation.kind != .transfer:
                return false
            default:
                break
            }
        }

        if let account, !transaction.postings.contains(where: { $0.account == account || $0.account.hasPrefix(account + ":") }) {
            return false
        }

        if !tags.isEmpty {
            let transactionTags = Set(transaction.tags ?? [])
            guard !transactionTags.isDisjoint(with: tags) else { return false }
        }

        let words = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \Character.isWhitespace)
        guard !words.isEmpty else { return true }

        let searchable = ([
            transaction.date,
            transaction.payee,
            transaction.narration,
        ] + transaction.postings.map(\.account) + (transaction.tags ?? []).map { "#\($0)" })
            .joined(separator: " ")
            .lowercased()
        return words.allSatisfy(searchable.contains)
    }
}

/// Display-only context derived from postings; it never changes amounts or write payloads.
/// Everything `TransactionCategoryPresentation` needs from a transaction, without
/// the transaction. Full-range scans group by this key so category totals can be
/// labelled later with the current account labels instead of retaining rows.
enum TransactionCategoryKey: Hashable, Sendable {
    case multiple
    case category(String)
    /// nil on either side means several accounts ("多个账户").
    case transfer(from: String?, to: String?)
    case equity
    case uncategorized

    init(transaction: LedgerTransaction) {
        let postings = transaction.postings.filter { $0.amount != 0 }
        let categories = Set(postings.filter {
            $0.account.hasPrefix("Expenses:") || $0.account.hasPrefix("Income:")
        }.map(\.account))
        if categories.count > 1 {
            self = .multiple
        } else if let account = categories.first {
            self = .category(account)
        } else {
            let funding = postings.filter {
                $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:")
            }
            let outgoing = Set(funding.filter { $0.amount < 0 }.map(\.account))
            let incoming = Set(funding.filter { $0.amount > 0 }.map(\.account))
            if !outgoing.isEmpty, !incoming.isEmpty {
                self = .transfer(from: outgoing.count == 1 ? outgoing.first : nil,
                                 to: incoming.count == 1 ? incoming.first : nil)
            } else if postings.contains(where: { $0.account.hasPrefix("Equity:") }) {
                self = .equity
            } else {
                self = .uncategorized
            }
        }
    }

    /// Retained UTF-8 payload, for callers that account bounded state.
    var accounts: [String] {
        switch self {
        case .category(let account): [account]
        case .transfer(let from, let to): [from, to].compactMap { $0 }
        case .multiple, .equity, .uncategorized: []
        }
    }
}

struct TransactionCategoryPresentation: Equatable {
    let label: String

    init(transaction: LedgerTransaction, accountLabels: [String: String] = [:]) {
        self.init(key: TransactionCategoryKey(transaction: transaction), accountLabels: accountLabels)
    }

    init(key: TransactionCategoryKey, accountLabels: [String: String] = [:]) {
        func displayName(_ account: String) -> String {
            let label = accountLabels[account]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !label.isEmpty, label != account { return label }
            let path = account.split(separator: ":").dropFirst().joined(separator: " › ")
            return path.isEmpty ? account : path
        }

        switch key {
        case .multiple:
            label = String(localized: "多分类")
        case .category(let account):
            label = displayName(account)
        case .transfer(let from, let to):
            label = String(localized: "\(from.map(displayName) ?? String(localized: "多个账户")) → \(to.map(displayName) ?? String(localized: "多个账户"))")
        case .equity:
            label = String(localized: "权益调整")
        case .uncategorized:
            label = String(localized: "未分类")
        }
    }

    /// Cached because callers invoke this from view bodies — several of them
    /// inside `ForEach` closures — and a ledger can carry hundreds of accounts.
    /// Keyed by the exact `accounts` array so any content change misses.
    private static let accountLabelsCache = AccountLabelCache()

    private final class AccountLabelCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (signature: Int, labels: [String: String])?
        /// Last version handed out to callers, keyed by the exact map.
        private var versionEntry: (labels: [String: String], version: Int)?

        /// Cheap identity for an `[LedgerAccount]`. Comparing the arrays themselves
        /// is a full element-by-element `Equatable` walk of every account, which ran
        /// once per call site per body evaluation — hundreds of times per scroll
        /// pass. Hashing the fields that affect a label is O(n) over small values
        /// and gives a single `Int` to compare.
        private static func signature(_ accounts: [LedgerAccount]) -> Int {
            var hasher = Hasher()
            hasher.combine(accounts.count)
            for account in accounts {
                hasher.combine(account.account)
                hasher.combine(account.label)
                hasher.combine(account.alias)
            }
            return hasher.finalize()
        }

        /// Version for a label map. The full hash is computed once, when the map is
        /// built, and remembered; a caller holding that map gets it back in O(1).
        /// A map this cache did not build (a test fixture, say) falls back to
        /// hashing it, which is correct and only happens off the scroll path.
        func version(for labels: [String: String]) -> Int {
            lock.lock()
            defer { lock.unlock() }
            if let cached = versionEntry, cached.labels == labels { return cached.version }
            let version = Self.signature(labels)
            versionEntry = (labels, version)
            return version
        }

        private static func signature(_ labels: [String: String]) -> Int {
            var hasher = Hasher()
            hasher.combine(labels.count)
            for (key, value) in labels {
                hasher.combine(key)
                hasher.combine(value)
            }
            return hasher.finalize()
        }

        func labels(for accounts: [LedgerAccount]) -> [String: String] {
            let signature = Self.signature(accounts)
            lock.lock()
            if let cached = entry, cached.signature == signature {
                let labels = cached.labels
                lock.unlock()
                return labels
            }
            lock.unlock()

            let labels = accounts.reduce(into: [String: String]()) { result, account in
                let label = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
                result[account.account] = label.isEmpty || label == account.account
                    ? (account.alias ?? account.account) : label
            }

            lock.lock()
            entry = (signature, labels)
            // Seed the version so the first per-row lookup is a hit, not a re-hash.
            versionEntry = (labels, Self.signature(labels))
            lock.unlock()
            return labels
        }
    }

    /// Identity for a label map, used to key per-row presentation caches. Default
    /// dictionaries are copied on write, so the map a view holds is one of the few
    /// instances `AccountLabelCache` produced; remembering its version keeps the
    /// per-row lookup O(1) instead of walking the dictionary for every visible row.
    static func labelsVersion(_ labels: [String: String]) -> Int {
        accountLabelsCache.version(for: labels)
    }

    static func accountLabels(_ accounts: [LedgerAccount]) -> [String: String] {
        accountLabelsCache.labels(for: accounts)
    }
}

struct TransactionPresentation: Equatable {
    let kind: TransactionKind
    let title: String
    let subtitle: String
    let minorUnits: Int
    let currency: String
    let isRefund: Bool

    init(transaction: LedgerTransaction) {
        title = transaction.payee.isEmpty
            ? (transaction.narration.isEmpty ? String(localized: "未命名交易") : transaction.narration)
            : transaction.payee

        if !transaction.payee.isEmpty, !transaction.narration.isEmpty {
            subtitle = transaction.narration
        } else {
            subtitle = transaction.postings.first?.account ?? ""
        }

        // Two small passes instead of two allocating filters. The order matters:
        // expense is summed and acted on before income is touched, exactly like the
        // original `filter` + `reduce` version. Summing both up front would evaluate
        // an income total that a real ledger never needs, and `Int.max + 1` traps
        // even when the expense branch returns first.
        var expenseTotal = 0
        var expenseCurrency: String?
        var hasExpense = false
        for posting in transaction.postings where posting.amount != 0 && posting.account.hasPrefix("Expenses:") {
            if !hasExpense { hasExpense = true; expenseCurrency = posting.currency }
            expenseTotal += posting.amount
        }
        if hasExpense {
            if expenseTotal < 0 {
                kind = .income
                minorUnits = abs(expenseTotal)
                currency = expenseCurrency ?? "CNY"
                isRefund = true
                return
            } else if expenseTotal > 0 {
                kind = .expense
                minorUnits = expenseTotal
                currency = expenseCurrency ?? "CNY"
                isRefund = false
                return
            }
        }

        var incomeTotal = 0
        var incomeCurrency: String?
        var hasIncome = false
        for posting in transaction.postings where posting.amount != 0 && posting.account.hasPrefix("Income:") {
            if !hasIncome { hasIncome = true; incomeCurrency = posting.currency }
            incomeTotal += posting.amount
        }
        if hasIncome {
            if incomeTotal > 0 {
                kind = .expense
                minorUnits = incomeTotal
                currency = incomeCurrency ?? "CNY"
                isRefund = false
                return
            } else if incomeTotal < 0 {
                kind = .income
                minorUnits = abs(incomeTotal)
                currency = incomeCurrency ?? "CNY"
                let metadataType = transaction.metadata?["type"]?.stringValue ?? ""
                isRefund = transaction.narration.contains("退款")
                    || transaction.payee.contains("退款")
                    || metadataType.contains("退款")
                return
            }
        }

        let posting = transaction.postings.max { abs($0.amount) < abs($1.amount) }
        kind = .transfer
        minorUnits = abs(posting?.amount ?? 0)
        currency = posting?.currency ?? "CNY"
        isRefund = false
    }
}

struct BalanceSheetTotals: Equatable {
    let assets: Int
    let liabilities: Int
    let netWorth: Int
}

extension BalanceSheetTotals {
    /// Liabilities keep their Beancount sign: a card balance is normally
    /// negative, so debt is `-Σ` of the Liabilities valuations. An overpaid
    /// card (a positive balance) reduces debt instead of adding to it, and
    /// `netWorth` stays `assets - liabilities`.
    init(assets: Int, liabilityBalance: Int) {
        self.init(assets: assets, liabilities: -liabilityBalance, netWorth: assets + liabilityBalance)
    }

    /// Totals over account rows, classified by account prefix like
    /// `LedgerBootstrap.balanceSheetTotals` rather than by display group, so a
    /// `Liabilities:Payable` row in the 应收 group still counts as a liability
    /// and an Assets row in the 其他 group is still an asset. Uses the period
    /// closing valuation where the row has one.
    init(closingRows rows: [AccountBalanceRow]) {
        self.init(rows: rows) { $0.periodBalancesAvailable ? $0.closingValuation : $0.valuation }
    }

    private init(rows: [AccountBalanceRow], value valuation: (AccountBalanceRow) -> Int) {
        var assets = 0
        var liabilityBalance = 0
        for row in rows {
            let value = valuation(row)
            if row.account.hasPrefix("Assets:") {
                assets += value
            } else if row.account.hasPrefix("Liabilities:") {
                liabilityBalance += value
            }
        }
        self.init(assets: assets, liabilityBalance: liabilityBalance)
    }

    /// The same totals on the day before the period starts. Meaningful only
    /// for rows that carry period balances.
    init(openingRows rows: [AccountBalanceRow]) {
        self.init(rows: rows, value: \.openingValuation)
    }
}

/// The balance sheet at both ends of the page's period, from the rows the
/// accounts page totals, so 概览 and 账户 agree for any period.
struct PeriodBalanceSheet: Equatable {
    let opening: BalanceSheetTotals
    let closing: BalanceSheetTotals

    /// nil when the ledger held nothing before the period: there is no
    /// earlier figure to compare with.
    var netWorthChange: Int? {
        guard opening.assets != 0 || opening.liabilities != 0 else { return nil }
        return closing.netWorth - opening.netWorth
    }
}

struct AccountBalanceRow: Identifiable, Equatable {
    let account: String
    let label: String
    let group: String
    let nativeCurrency: String
    let nativeAmount: Int
    let valuationCurrency: String
    let valuation: Int
    let valuationMissing: Bool
    let periodBalancesAvailable: Bool
    let openingNativeAmount: Int
    let closingNativeAmount: Int
    let periodNativeChange: Int
    let openingValuation: Int
    let closingValuation: Int
    let periodValuationChange: Int
    let periodValuationMissing: Bool

    var id: String { "\(account):\(nativeCurrency)" }
}

struct AccountBalanceSection: Identifiable, Equatable {
    let id: String
    let title: String
    let rows: [AccountBalanceRow]
}

enum AccountBalanceCategory: String, CaseIterable, Equatable, Identifiable {
    case all
    case assets
    case liabilities

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .assets: String(localized: "资产")
        case .liabilities: String(localized: "负债")
        }
    }

    func includes(_ row: AccountBalanceRow) -> Bool {
        switch self {
        case .all:
            true
        case .assets:
            row.account.hasPrefix("Assets:")
        case .liabilities:
            row.account.hasPrefix("Liabilities:")
        }
    }
}

extension LedgerBootstrap {
    var periodAccountBalancesAvailable: Bool {
        !accountBalances.isEmpty && accountBalances.allSatisfy { $0.periodAvailable == true }
    }

    /// nil when the server sent no period balances.
    var periodBalanceSheet: PeriodBalanceSheet? {
        guard periodAccountBalancesAvailable else { return nil }
        let rows = accountSections(periodBalancesAvailable: true).flatMap(\.rows)
        return PeriodBalanceSheet(opening: BalanceSheetTotals(openingRows: rows), closing: BalanceSheetTotals(closingRows: rows))
    }

    /// Current balances, whatever period the page shows.
    var balanceSheetTotals: BalanceSheetTotals {
        let valid = accountBalances.filter { !($0.valuationMissing ?? false) }
        let assets = valid
            .filter { $0.account.hasPrefix("Assets:") }
            .reduce(0) { $0 + $1.valuation }
        let liabilityBalance = valid
            .filter { $0.account.hasPrefix("Liabilities:") }
            .reduce(0) { $0 + $1.valuation }
        return BalanceSheetTotals(assets: assets, liabilityBalance: liabilityBalance)
    }

    var accountSections: [AccountBalanceSection] {
        accountSections(periodBalancesAvailable: periodAccountBalancesAvailable)
    }

    func accountSections(periodBalancesAvailable: Bool) -> [AccountBalanceSection] {
        let accountIndex = accounts.reduce(into: [String: LedgerAccount]()) { index, account in
            index[account.account] = account
        }
        let rows = accountBalances.map { balance -> AccountBalanceRow in
            let account = accountIndex[balance.account]
            return AccountBalanceRow(
                account: balance.account,
                label: account?.displayLabel ?? balance.account.split(separator: ":").last.map(String.init) ?? balance.account,
                group: account?.group.isEmpty == false ? account!.group : Self.fallbackGroup(for: balance.account),
                nativeCurrency: balance.currency,
                nativeAmount: balance.amount,
                valuationCurrency: balance.valuationCurrency,
                valuation: balance.valuation,
                valuationMissing: balance.valuationMissing ?? false,
                periodBalancesAvailable: periodBalancesAvailable,
                openingNativeAmount: periodBalancesAvailable ? (balance.openingAmount ?? balance.amount) : balance.amount,
                closingNativeAmount: periodBalancesAvailable ? (balance.closingAmount ?? balance.amount) : balance.amount,
                periodNativeChange: periodBalancesAvailable ? (balance.periodChange ?? 0) : 0,
                openingValuation: periodBalancesAvailable ? (balance.openingValuation ?? balance.valuation) : balance.valuation,
                closingValuation: periodBalancesAvailable ? (balance.closingValuation ?? balance.valuation) : balance.valuation,
                periodValuationChange: periodBalancesAvailable ? (balance.periodValuationChange ?? 0) : 0,
                periodValuationMissing: periodBalancesAvailable
                    ? (balance.periodValuationMissing ?? (balance.valuationMissing ?? false))
                    : (balance.valuationMissing ?? false)
            )
        }

        let grouped = Dictionary(grouping: rows, by: \.group)
        return grouped
            .map { key, rows in
                AccountBalanceSection(
                    id: key,
                    title: Self.groupTitle(key),
                    rows: rows.sorted {
                        $0.label.localizedStandardCompare($1.label) == .orderedAscending
                    }
                )
            }
            .sorted { Self.groupRank($0.id) < Self.groupRank($1.id) }
    }

    private static func fallbackGroup(for account: String) -> String {
        if account.hasPrefix("Assets:") { return "asset" }
        if account.hasPrefix("Liabilities:") { return "liability" }
        if account.hasPrefix("Income:") { return "income" }
        if account.hasPrefix("Expenses:") { return "expense" }
        if account.hasPrefix("Equity:") { return "equity" }
        return "other"
    }

    private static func groupTitle(_ group: String) -> String {
        switch group {
        case "cash": return String(localized: "现金与支付")
        case "credit": return String(localized: "信用账户")
        case "liability": return String(localized: "负债")
        case "wealth": return String(localized: "储蓄与资产")
        case "receivable": return String(localized: "应收")
        case "asset": return String(localized: "资产")
        case "expense": return String(localized: "支出账户")
        case "income": return String(localized: "收入账户")
        case "equity": return String(localized: "权益")
        default: return String(localized: "其他")
        }
    }

    private static func groupRank(_ group: String) -> Int {
        let order = ["cash", "credit", "liability", "wealth", "receivable", "asset", "expense", "income", "equity", "other"]
        return order.firstIndex(of: group) ?? order.count
    }
}

extension LedgerAccount {
    var displayLabel: String {
        let trimmedAlias = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedAlias.isEmpty {
            return trimmedAlias.split(separator: "/").first.map(String.init) ?? trimmedAlias
        }
        if !label.isEmpty { return label }
        return account.split(separator: ":").last.map(String.init) ?? account
    }
}

enum LedgerDateText {
    static func monthTitle(start: String) -> String {
        guard let date = parse(start) else { return start }
        return date.formatted(.dateTime.year().month(.wide).locale(LedgerLocale.current))
    }

    static func shortDate(_ raw: String) -> String {
        guard let date = parse(raw) else { return raw }
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
    }

    private static func parse(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }
}

// MARK: - Pending Transactions (待整理收件箱)

enum PendingTransactionReason: Hashable, Identifiable, Sendable {
    case uncategorized(account: String)
    case needsReviewFlag
    case pendingTag(String)
    case missingPayee

    var id: String {
        switch self {
        case .uncategorized(let acc): return "uncategorized:\(acc)"
        case .needsReviewFlag: return "needsReviewFlag"
        case .pendingTag(let tag): return "pendingTag:\(tag)"
        case .missingPayee: return "missingPayee"
        }
    }

    var label: String {
        switch self {
        case .uncategorized(let acc):
            let short = acc.replacingOccurrences(of: "Expenses:", with: "").replacingOccurrences(of: "Income:", with: "")
            return String(localized: "分类未明确 (\(short))")
        case .needsReviewFlag:
            return String(localized: "标记待核对 (!)")
        case .pendingTag(let tag):
            return String(localized: "带有 #\(tag) 标签")
        case .missingPayee:
            return String(localized: "缺少商户信息")
        }
    }

    var badgeText: String {
        switch self {
        case .uncategorized: return String(localized: "未分类")
        case .needsReviewFlag: return String(localized: "待核对")
        case .pendingTag: return String(localized: "待确认")
        case .missingPayee: return String(localized: "缺商户")
        }
    }
}

enum PendingTransactionClassifier {
    private static let pendingTagNames: Set<String> = [
        "待确认", "待整理", "todo", "review", "待查", "核对", "待分类"
    ]

    private static let unknownAccountPrefixes: [String] = [
        "expenses:unknown", "expenses:other", "expenses:uncategorized",
        "expenses:待分类", "expenses:未分类", "expenses:待整理",
        "income:unknown", "equity:ufo", "expenses:pending"
    ]

    private static let genericPayeePlaceholders: Set<String> = [
        "商户", "特约商户", "微信支付", "支付宝", "扫二维码付款",
        "微信支付商户", "美团平台商户", "财付通", "银行交易"
    ]

    static func evaluate(_ transaction: LedgerTransaction) -> [PendingTransactionReason] {
        var reasons: [PendingTransactionReason] = []

        // 1. Unknown / Uncategorized postings
        for posting in transaction.postings {
            let lower = posting.account.lowercased()
            if unknownAccountPrefixes.contains(where: { lower.hasPrefix($0) }) {
                reasons.append(.uncategorized(account: posting.account))
            }
        }

        // 2. Needs review flag / metadata
        let isFlagged = transaction.pendingReviewFlag == true
            || transaction.editableEntry?.flag == "!"
            || transaction.editableEntry?.needsReview == true
            || transaction.metadata?["needs_review"]?.stringValue?.lowercased() == "true"
            || transaction.metadata?["status"]?.stringValue?.lowercased() == "pending"
        if isFlagged {
            reasons.append(.needsReviewFlag)
        }

        // 3. Pending tags
        if let tags = transaction.tags {
            for tag in tags {
                if pendingTagNames.contains(tag.lowercased()) {
                    reasons.append(.pendingTag(tag))
                }
            }
        }

        // 4. Missing or generic payee. The payee is optional in quick entry,
        // so a meaningful narration (`2026-11-10 * "餐饮"`) is enough.
        let trimmedPayee = transaction.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPayee.isEmpty || genericPayeePlaceholders.contains(trimmedPayee) {
            let trimmedNarration = transaction.narration.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedNarration.isEmpty || genericPayeePlaceholders.contains(trimmedNarration) {
                reasons.append(.missingPayee)
            }
        }

        return reasons
    }
}

extension LedgerTransaction {
    var pendingReasons: [PendingTransactionReason] {
        PendingTransactionClassifier.evaluate(self)
    }

    var isPendingReview: Bool {
        !pendingReasons.isEmpty
    }

    /// Generates an updated entry replacing an account (e.g. Expenses:Unknown -> Expenses:Food:Dinner).
    func entryReplacingAccount(from oldAccount: String, to newAccount: String) -> LedgerTransactionEntry {
        let baseline = editableEntry
        let date = baseline?.date ?? self.date
        let flag = baseline?.flag
        let payee = baseline?.payee ?? self.payee
        let narration = baseline?.narration ?? self.narration
        let metadata = baseline?.metadata ?? self.metadata ?? [:]
        let tags = baseline?.tags ?? self.tags ?? []
        let links = baseline?.links ?? []

        let postings: [LedgerTransactionEntryPosting]
        if let baselinePostings = baseline?.postings {
            postings = baselinePostings.map { posting in
                if posting.account == oldAccount || (oldAccount.isEmpty && posting.account.lowercased().contains("unknown")) {
                    return LedgerTransactionEntryPosting(
                        account: newAccount,
                        flag: posting.flag,
                        amount: posting.amount,
                        currency: posting.currency,
                        costKind: posting.costKind,
                        costAmount: posting.costAmount,
                        costCurrency: posting.costCurrency,
                        costSpec: posting.costSpec,
                        priceKind: posting.priceKind,
                        priceAmount: posting.priceAmount,
                        priceCurrency: posting.priceCurrency
                    )
                }
                return posting
            }
        } else {
            postings = self.postings.map { posting in
                let targetAccount = (posting.account == oldAccount || (oldAccount.isEmpty && posting.account.lowercased().contains("unknown")))
                    ? newAccount
                    : posting.account
                let amountStr = String(format: "%.2f", Double(posting.amount) / 100.0)
                return LedgerTransactionEntryPosting(
                    account: targetAccount,
                    flag: nil,
                    amount: amountStr,
                    currency: posting.currency ?? "CNY"
                )
            }
        }

        return LedgerTransactionEntry(
            date: date,
            flag: flag,
            payee: payee,
            narration: narration,
            metadata: metadata,
            tags: tags,
            links: links,
            postings: postings
        )
    }

    /// Generates an updated entry clearing the pending review flags and tags.
    func entryMarkingVerified() -> LedgerTransactionEntry {
        let baseline = editableEntry
        let date = baseline?.date ?? self.date
        let flag = (baseline?.flag == "!") ? nil : baseline?.flag
        let payee = baseline?.payee ?? self.payee
        let narration = baseline?.narration ?? self.narration
        var metadata = baseline?.metadata ?? self.metadata ?? [:]
        metadata.removeValue(forKey: "needs_review")
        metadata.removeValue(forKey: "status")

        let pendingTags: Set<String> = ["待确认", "待整理", "todo", "review", "待查", "核对", "待分类"]
        let originalTags = baseline?.tags ?? self.tags ?? []
        let cleanedTags = originalTags.filter { !pendingTags.contains($0.lowercased()) }
        let links = baseline?.links ?? []

        let postings: [LedgerTransactionEntryPosting]
        if let baselinePostings = baseline?.postings {
            postings = baselinePostings
        } else {
            postings = self.postings.map { posting in
                let amountStr = String(format: "%.2f", Double(posting.amount) / 100.0)
                return LedgerTransactionEntryPosting(
                    account: posting.account,
                    flag: nil,
                    amount: amountStr,
                    currency: posting.currency ?? "CNY"
                )
            }
        }

        return LedgerTransactionEntry(
            date: date,
            flag: flag,
            payee: payee,
            narration: narration,
            metadata: metadata,
            tags: cleanedTags,
            links: links,
            postings: postings
        )
    }

    /// Generates an updated entry with new payee and/or narration.
    func entryUpdatingPayee(_ newPayee: String, narration newNarration: String? = nil) -> LedgerTransactionEntry {
        let baseline = editableEntry
        let date = baseline?.date ?? self.date
        let flag = baseline?.flag
        let payee = newPayee.trimmingCharacters(in: .whitespacesAndNewlines)
        let narration = (newNarration ?? baseline?.narration ?? self.narration).trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = baseline?.metadata ?? self.metadata ?? [:]
        let tags = baseline?.tags ?? self.tags ?? []
        let links = baseline?.links ?? []

        let postings: [LedgerTransactionEntryPosting]
        if let baselinePostings = baseline?.postings {
            postings = baselinePostings
        } else {
            postings = self.postings.map { posting in
                let amountStr = String(format: "%.2f", Double(posting.amount) / 100.0)
                return LedgerTransactionEntryPosting(
                    account: posting.account,
                    flag: nil,
                    amount: amountStr,
                    currency: posting.currency ?? "CNY"
                )
            }
        }

        return LedgerTransactionEntry(
            date: date,
            flag: flag,
            payee: payee,
            narration: narration,
            metadata: metadata,
            tags: tags,
            links: links,
            postings: postings
        )
    }
}

// MARK: - Event & Tag Project Accounting (标签 / 事件独立核算)

struct EventTagCategoryBreakdown: Identifiable, Equatable, Sendable {
    let account: String
    let label: String
    let amount: Int // minor units (cents)
    let percentage: Double // 0.0 to 1.0
    var id: String { account }
}

struct EventTagDailyPoint: Identifiable, Equatable, Sendable {
    let date: String
    let amount: Int // net expense in cents
    var id: String { date }
}

struct EventTagSummary: Codable, Identifiable, Equatable, Sendable {
    let tag: String
    let transactionCount: Int
    let totalExpense: Int // net of refunds
    let totalIncome: Int
    let netSpend: Int
    let currency: String
    let startDate: String?
    let endDate: String?
    let daysCount: Int
    let dailyAverage: Int
    /// Spending and income apart for each currency, which the totals above are not.
    var amounts: [EventTagAmount] = []
    /// Oldest first; empty when there are too many (`EventTagDayTally`).
    var days: [EventTagDay] = []
    var id: String { tag }
}

struct EventTagReport: Equatable, Sendable {
    let tag: String
    let transactions: [LedgerTransaction]
    let totalExpense: Int // net of refunds
    let totalIncome: Int
    let netSpend: Int
    let currency: String
    let startDate: String?
    let endDate: String?
    let daysCount: Int
    let dailyAverage: Int
    let categoryBreakdown: [EventTagCategoryBreakdown]
    let dailySeries: [EventTagDailyPoint]
}

enum EventTagCalculator {
    static func generateReport(
        tag: String,
        from transactions: [LedgerTransaction],
        accountLabels: [String: String] = [:]
    ) -> EventTagReport {
        let matched = transactions
            .filter { ($0.tags ?? []).contains(tag) }
            .sorted { $0.date > $1.date }

        guard !matched.isEmpty else {
            return EventTagReport(
                tag: tag,
                transactions: [],
                totalExpense: 0,
                totalIncome: 0,
                netSpend: 0,
                currency: "CNY",
                startDate: nil,
                endDate: nil,
                daysCount: 0,
                dailyAverage: 0,
                categoryBreakdown: [],
                dailySeries: []
            )
        }

        var totalExpense = 0
        var totalIncome = 0
        var categoryTotals: [String: Int] = [:]
        var dailyTotals: [String: Int] = [:]
        var primaryCurrency = "CNY"

        for tx in matched {
            // Net expenses
            let expensePostings = tx.postings.filter { $0.account.hasPrefix("Expenses:") }
            let netTxExpense = expensePostings.reduce(0) { $0 + $1.amount }
            if netTxExpense > 0 {
                totalExpense += netTxExpense
            } else if netTxExpense < 0 {
                totalExpense += netTxExpense // refunds reduce expense
            }

            // Category breakdown
            for p in expensePostings {
                categoryTotals[p.account, default: 0] += p.amount
                if let curr = p.currency, !curr.isEmpty { primaryCurrency = curr }
            }

            // Income
            let incomePostings = tx.postings.filter { $0.account.hasPrefix("Income:") }
            let netTxIncome = incomePostings.reduce(0) { $0 + $1.amount }
            if netTxIncome < 0 {
                totalIncome += abs(netTxIncome)
            }

            // Daily series (signed expense)
            if netTxExpense != 0 {
                dailyTotals[tx.date, default: 0] += netTxExpense
            }
        }

        totalExpense = max(0, totalExpense)
        let netSpend = max(0, totalExpense - totalIncome)

        // Date range & days count
        let sortedDates = matched.map(\.date).sorted()
        let startDate = sortedDates.first
        let endDate = sortedDates.last

        var daysCount = 1
        if let s = startDate, let e = endDate,
           let d1 = LedgerDateRange.parse(s), let d2 = LedgerDateRange.parse(e) {
            let diff = Calendar.current.dateComponents([.day], from: d1, to: d2).day ?? 0
            daysCount = max(1, abs(diff) + 1)
        }

        let dailyAverage = daysCount > 0 ? totalExpense / daysCount : totalExpense

        // Category breakdown
        let positiveCategories = categoryTotals.filter { $0.value > 0 }
        let totalCatAmount = positiveCategories.values.reduce(0, +)
        let categoryBreakdown = positiveCategories
            .map { account, amount in
                let label = accountLabels[account] ?? account.replacingOccurrences(of: "Expenses:", with: "")
                let percentage = totalCatAmount > 0 ? Double(amount) / Double(totalCatAmount) : 0.0
                return EventTagCategoryBreakdown(
                    account: account,
                    label: label,
                    amount: amount,
                    percentage: percentage
                )
            }
            .sorted { $0.amount > $1.amount }

        // Daily series
        let dailySeries = dailyTotals
            .map { date, amount in
                EventTagDailyPoint(date: date, amount: max(0, amount))
            }
            .sorted { $0.date < $1.date }

        return EventTagReport(
            tag: tag,
            transactions: matched,
            totalExpense: totalExpense,
            totalIncome: totalIncome,
            netSpend: netSpend,
            currency: primaryCurrency,
            startDate: startDate,
            endDate: endDate,
            daysCount: daysCount,
            dailyAverage: dailyAverage,
            categoryBreakdown: categoryBreakdown,
            dailySeries: dailySeries
        )
    }

    /// Memoizes the last aggregation.
    ///
    /// `LedgerEventsView`, `LedgerEventReportView` and `TerminalAnalysisViews` all call
    /// `summarizeAllTags` from computed properties inside view bodies, so an
    /// unrelated publish recomputes the whole scan. The result depends only on
    /// the transactions and labels, so the last pair is kept.
    private final class SummaryCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (transactions: [LedgerTransaction], labels: [String: String], summaries: [EventTagSummary])?

        func summaries(for transactions: [LedgerTransaction], labels: [String: String]) -> [EventTagSummary]? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry, entry.labels == labels, entry.transactions == transactions else { return nil }
            return entry.summaries
        }

        func store(_ summaries: [EventTagSummary], for transactions: [LedgerTransaction], labels: [String: String]) {
            lock.lock()
            entry = (transactions, labels, summaries)
            lock.unlock()
        }
    }

    private static let summaryCache = SummaryCache()

    /// Aggregates every tag in a single pass over `transactions`.
    ///
    /// The previous shape called `generateReport` once per distinct tag, and each
    /// call rescanned the whole transaction array. That is O(tags × transactions)
    /// and it ran from view bodies, so it re-executed on every render. Bucketing
    /// transaction indices in one pass makes it O(transactions + tags × log).
    ///
    /// The reported currency is the last non-empty expense currency in
    /// date-descending order, which is what `generateReport` produced. It depends
    /// on iteration order, so the matched transactions are still sorted per tag
    /// before their currency is read.
    static func summarizeAllTags(
        from transactions: [LedgerTransaction],
        accountLabels: [String: String] = [:]
    ) -> [EventTagSummary] {
        if let cached = summaryCache.summaries(for: transactions, labels: accountLabels) { return cached }
        struct Accumulator {
            var transactionCount = 0
            var totalExpense = 0
            var totalIncome = 0
            var startDate: String?
            var endDate: String?
            var indices: [Int] = []
            var tally = EventTagDayTally()
        }

        var totals: [String: Accumulator] = [:]

        for (index, tx) in transactions.enumerated() {
            guard let tags = tx.tags, !tags.isEmpty else { continue }

            // Per-transaction accounting is tag-independent: compute once, reuse
            // for every tag carried by this transaction.
            var expense = 0
            var income = 0
            for posting in tx.postings {
                if posting.account.hasPrefix("Expenses:") {
                    expense += posting.amount
                } else if posting.account.hasPrefix("Income:") {
                    income += posting.amount
                }
            }
            let countedIncome = income < 0 ? abs(income) : 0
            let amounts = EventTagAmount.of(tx.postings)

            // A transaction may repeat a tag; the original per-tag filter counted
            // it once, so dedupe before accumulating.
            var seenTags = Set<String>()
            for tag in tags where !tag.isEmpty {
                guard seenTags.insert(tag).inserted else { continue }
                var entry = totals[tag] ?? Accumulator()
                entry.transactionCount += 1
                entry.totalExpense += expense
                entry.totalIncome += countedIncome
                entry.indices.append(index)
                entry.tally.add(date: tx.date, amounts: amounts)
                if entry.startDate == nil || tx.date < entry.startDate! { entry.startDate = tx.date }
                if entry.endDate == nil || tx.date > entry.endDate! { entry.endDate = tx.date }
                totals[tag] = entry
            }
        }

        let summaries = totals.map { tag, entry -> EventTagSummary in
            let totalExpense = max(0, entry.totalExpense)
            let netSpend = max(0, totalExpense - entry.totalIncome)

            var daysCount = 1
            if let start = entry.startDate, let end = entry.endDate,
               let from = LedgerDateRange.parse(start), let to = LedgerDateRange.parse(end) {
                let difference = Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0
                daysCount = max(1, abs(difference) + 1)
            }

            // Preserve `generateReport`'s date-descending scan for the currency.
            var currency = "CNY"
            let ordered = entry.indices
                .map { (date: transactions[$0].date, index: $0) }
                .sorted { $0.date > $1.date }
            for item in ordered {
                for posting in transactions[item.index].postings
                where posting.account.hasPrefix("Expenses:") {
                    if let code = posting.currency, !code.isEmpty { currency = code }
                }
            }

            return EventTagSummary(
                tag: tag,
                transactionCount: entry.transactionCount,
                totalExpense: totalExpense,
                totalIncome: entry.totalIncome,
                netSpend: netSpend,
                currency: currency,
                startDate: entry.startDate,
                endDate: entry.endDate,
                daysCount: daysCount,
                dailyAverage: daysCount > 0 ? totalExpense / daysCount : totalExpense,
                amounts: entry.tally.amounts,
                days: entry.tally.sortedDays
            )
        }

        // Tags previously came from a `Set`, so ties resolved differently on
        // every launch. Break them on the tag name to keep the list stable.
        let sorted = summaries.sorted {
            if let e1 = $0.endDate, let e2 = $1.endDate, e1 != e2 {
                return e1 > e2
            }
            if $0.totalExpense != $1.totalExpense {
                return $0.totalExpense > $1.totalExpense
            }
            return $0.tag < $1.tag
        }
        summaryCache.store(sorted, for: transactions, labels: accountLabels)
        return sorted
    }
}

/// Native-only bounded overview projection. Totals include every positive net
/// category, while only the top four carry representative transactions for icons.
/// Count and highest expense cover all rows in the range, not just categories.
struct LedgerOverviewCategories: Codable, Sendable {
    let revision: String
    let start: String
    let end: String
    let sensitiveUnlocked: Bool
    let positiveTotalMinorUnits: Int
    let transactionCount: Int
    let highestExpense: HighestExpense?
    let categories: [Category]
    /// Currency the category totals are valued in. nil from engines that summed
    /// raw posting minor units across currencies.
    let currency: String?

    struct HighestExpense: Codable, Equatable, Sendable {
        let title: String
        let minorUnits: Int
    }

    private enum CodingKeys: String, CodingKey {
        case revision, start, end, sensitiveUnlocked, positiveTotalMinorUnits
        case transactionCount, highestExpense, categories, currency
    }

    init(revision: String, start: String, end: String, sensitiveUnlocked: Bool,
         positiveTotalMinorUnits: Int, transactionCount: Int, highestExpense: HighestExpense?,
         categories: [Category], currency: String? = nil) {
        self.revision = revision
        self.start = start
        self.end = end
        self.sensitiveUnlocked = sensitiveUnlocked
        self.positiveTotalMinorUnits = positiveTotalMinorUnits
        self.transactionCount = transactionCount
        self.highestExpense = highestExpense
        self.categories = categories
        self.currency = currency
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        revision = try values.decode(String.self, forKey: .revision)
        start = try values.decode(String.self, forKey: .start)
        end = try values.decode(String.self, forKey: .end)
        sensitiveUnlocked = try values.decode(Bool.self, forKey: .sensitiveUnlocked)
        positiveTotalMinorUnits = try values.decode(Int.self, forKey: .positiveTotalMinorUnits)
        transactionCount = try values.decode(Int.self, forKey: .transactionCount)
        // decodeIfPresent would incorrectly accept an old/missing contract field
        // as a successful range with no expenses. Optional.decode requires the key.
        highestExpense = try values.decode(HighestExpense?.self, forKey: .highestExpense)
        categories = try values.decode([Category].self, forKey: .categories)
        currency = try values.decodeIfPresent(String.self, forKey: .currency)
        guard transactionCount >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .transactionCount, in: values,
                debugDescription: "Overview transaction count must be nonnegative")
        }
        if let highestExpense, highestExpense.minorUnits <= 0 || transactionCount == 0 {
            throw DecodingError.dataCorruptedError(forKey: .highestExpense, in: values,
                debugDescription: "Overview highest expense requires a positive amount and nonzero count")
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(revision, forKey: .revision)
        try values.encode(start, forKey: .start)
        try values.encode(end, forKey: .end)
        try values.encode(sensitiveUnlocked, forKey: .sensitiveUnlocked)
        try values.encode(positiveTotalMinorUnits, forKey: .positiveTotalMinorUnits)
        try values.encode(transactionCount, forKey: .transactionCount)
        // Successful absence is an explicit JSON null, never an omitted key.
        try values.encode(highestExpense, forKey: .highestExpense)
        try values.encode(categories, forKey: .categories)
        try values.encodeIfPresent(currency, forKey: .currency)
    }

    struct Category: Codable, Sendable {
        let label: String
        let totalMinorUnits: Int
        let positiveTransactionCount: Int
        let representative: LedgerTransaction
    }
}

/// Portable adapter for the existing overview count and spending-rhythm views.
/// nil means unavailable, whereas a successful nil highestExpense means no expense.
struct OverviewTransactionStats: Equatable, Sendable {
    let transactionCount: Int
    let highestExpense: LedgerOverviewCategories.HighestExpense?

    init?(isLocal: Bool, aggregate: LedgerOverviewCategories?, transactions: [LedgerTransaction]) {
        if isLocal {
            guard let aggregate else { return nil }
            transactionCount = aggregate.transactionCount
            highestExpense = aggregate.highestExpense
        } else {
            transactionCount = transactions.count
            highestExpense = transactions.compactMap { transaction in
                let presentation = TransactionPresentation(transaction: transaction)
                guard presentation.kind == .expense, !presentation.isRefund,
                      presentation.minorUnits > 0 else { return nil }
                return LedgerOverviewCategories.HighestExpense(title: presentation.title,
                    minorUnits: presentation.minorUnits)
            }.max { $0.minorUnits < $1.minorUnits }
        }
    }
}

/// The overview's 本期指标 grid. Every figure comes from the bootstrap or the
/// category aggregate the page already holds, so the grid never waits on a
/// read of its own.
struct OverviewPeriodStats: Equatable {
    /// Days the daily figures divide by: the whole period once it has ended,
    /// otherwise the days up to and including today. nil for a period that has
    /// not started.
    let elapsedDays: Int?
    let isInProgress: Bool
    let dailyExpense: Int?
    let transactionCount: Int?
    let expenseMonthOverMonth: LedgerPeriodComparison?
    let incomeMonthOverMonth: LedgerPeriodComparison?
    let expenseYearOverYear: LedgerPeriodComparison?
    let incomeYearOverYear: LedgerPeriodComparison?
    /// Net worth at the end of the period and its change since the period
    /// began, which for a month is since the previous month end. Without
    /// period balances: the latest figure and its change since last month end.
    let netWorth: Int?
    let netWorthChange: Int?

    init(start: String, end: String, today: String, summary: LedgerSummary,
         comparisons: LedgerPeriodComparisons?, netWorthWindows: LedgerNetWorthWindows?,
         balanceSheet: PeriodBalanceSheet?, transactionCount: Int?) {
        let calendar = LedgerDateRange.calendar
        if let startDate = LedgerDateRange.parse(start), let endDate = LedgerDateRange.parse(end),
           let todayDate = LedgerDateRange.parse(today), todayDate >= startDate, endDate >= startDate {
            let last = min(todayDate, endDate)
            let days = (calendar.dateComponents([.day], from: startDate, to: last).day ?? 0) + 1
            elapsedDays = days
            isInProgress = todayDate <= endDate
            dailyExpense = summary.expense / days
        } else {
            elapsedDays = nil
            isInProgress = false
            dailyExpense = nil
        }
        self.transactionCount = transactionCount
        // Comparisons exist only for calendar months; a figure with no baseline says nothing.
        expenseMonthOverMonth = comparisons?.expense.monthOverMonth.nonEmpty
        incomeMonthOverMonth = comparisons?.income.monthOverMonth.nonEmpty
        expenseYearOverYear = comparisons?.expense.yearOverYear.nonEmpty
        incomeYearOverYear = comparisons?.income.yearOverYear.nonEmpty
        if let balanceSheet {
            netWorth = balanceSheet.closing.netWorth
            netWorthChange = balanceSheet.netWorthChange
        } else {
            netWorth = netWorthWindows?.latest?.netWorth
            netWorthChange = netWorthWindows?.monthChange
        }
    }
}

extension LedgerPeriodComparison {
    /// nil unless both periods have data to compare.
    var nonEmpty: LedgerPeriodComparison? { delta == nil ? nil : self }
}

// MARK: - Overview sections

/// A block of the overview page. Which blocks show, and in what order, is one
/// list per device shared by every ledger, like the compact tabs. A block with
/// nothing to say for the period hides itself rather than draw an empty frame.
enum OverviewSection: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case retention
    case periodStats
    case spendingTrend
    case spendingCategories
    case creditCards
    case topPayees
    case incomeBreakdown
    case balanceSheet
    case currencyExposure

    static let defaultSections: [OverviewSection] = allCases

    var id: String { rawValue }

    var title: String {
        switch self {
        case .retention: String(localized: "本期结余")
        case .periodStats: String(localized: "本期指标")
        case .spendingTrend: String(localized: "支出趋势")
        case .spendingCategories: String(localized: "支出分类")
        case .creditCards: String(localized: "信用卡待还")
        case .topPayees: String(localized: "商户排行")
        case .incomeBreakdown: String(localized: "收入构成")
        case .balanceSheet: String(localized: "资产与负债")
        case .currencyExposure: String(localized: "币种分布")
        }
    }

    var detail: String {
        switch self {
        case .retention: String(localized: "净结余、留存率与收支")
        case .periodStats: String(localized: "日均、笔数、环比与同比")
        case .spendingTrend: String(localized: "近 6 或 12 个月支出")
        case .spendingCategories: String(localized: "本期各分类支出占比")
        case .creditCards: String(localized: "每张卡的待还金额与还款日")
        case .topPayees: String(localized: "本期支出最多的商户")
        case .incomeBreakdown: String(localized: "本期收入来源")
        case .balanceSheet: String(localized: "总资产、总负债与负债率")
        case .currencyExposure: String(localized: "资产按原币种的占比")
        }
    }

    var systemImage: String {
        switch self {
        case .retention: "equal.circle"
        case .periodStats: "square.grid.2x2"
        case .spendingTrend: "chart.bar"
        case .spendingCategories: "list.bullet.indent"
        case .creditCards: "creditcard"
        case .topPayees: "storefront"
        case .incomeBreakdown: "arrow.down.circle"
        case .balanceSheet: "scalemass"
        case .currencyExposure: "dollarsign.arrow.circlepath"
        }
    }

    /// Keeps order, drops repeats, and falls back to the default page when
    /// nothing is left, so the overview is never blank by configuration.
    static func normalized(_ sections: [OverviewSection]) -> [OverviewSection] {
        var seen = Set<OverviewSection>()
        let normalized = sections.filter { seen.insert($0).inserted }
        return normalized.isEmpty ? defaultSections : normalized
    }
}

/// One block of the overview: a built-in section, or a saved artifact the
/// user pinned there. Stored as the section's raw value or `artifact:<id>`.
enum OverviewEntry: Hashable, Identifiable, Sendable {
    case section(OverviewSection)
    case artifact(String)

    static let artifactPrefix = "artifact:"
    static let defaultEntries: [OverviewEntry] = OverviewSection.defaultSections.map(Self.section)

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.artifactPrefix) {
            let id = String(rawValue.dropFirst(Self.artifactPrefix.count))
            guard LedgerAgentArtifactSpec.isValidID(id) else { return nil }
            self = .artifact(id)
        } else if let section = OverviewSection(rawValue: rawValue) {
            self = .section(section)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case let .section(section): section.rawValue
        case let .artifact(id): Self.artifactPrefix + id
        }
    }

    var id: String { rawValue }

    var section: OverviewSection? {
        if case let .section(section) = self { return section }
        return nil
    }

    var artifactID: String? {
        if case let .artifact(id) = self { return id }
        return nil
    }

    /// Keeps order and drops repeats. A list with nothing left is the default
    /// page, so the overview is never blank by configuration.
    static func normalized(_ entries: [OverviewEntry]) -> [OverviewEntry] {
        var seen = Set<OverviewEntry>()
        let normalized = entries.filter { seen.insert($0).inserted }
        return normalized.isEmpty ? defaultEntries : normalized
    }

    /// Stored raw values; ones a later build no longer knows are dropped.
    static func stored(_ rawValues: [String]?) -> [OverviewEntry] {
        guard let rawValues else { return defaultEntries }
        return normalized(rawValues.compactMap(OverviewEntry.init(rawValue:)))
    }
}

/// 信用卡待还: cards that owe something or have spending on the current bill,
/// most owed first (the server's order), with days left until the due date.
struct OverviewCreditCardSummary: Equatable {
    struct Row: Equatable, Identifiable {
        let card: LedgerCreditCard
        /// Days from today to the due date; negative once it has passed.
        let daysUntilDue: Int?
        var id: String { card.id }
    }

    let rows: [Row]
    let totalOutstanding: Int

    init?(cards: [LedgerCreditCard], today: String) {
        let active = cards.filter { $0.outstanding > 0 || $0.billCycleSpend > 0 }
        guard !active.isEmpty else { return nil }
        let todayDate = LedgerDateRange.parse(today)
        rows = active.map { card in
            let days = todayDate.flatMap { start in
                LedgerDateRange.parse(card.dueDate).flatMap {
                    LedgerDateRange.calendar.dateComponents([.day], from: start, to: $0).day
                }
            }
            return Row(card: card, daysUntilDue: days)
        }
        totalOutstanding = active.reduce(0) { $0 + $1.outstanding }
    }
}

/// A ranked list of named amounts with shares of their total, used by
/// 商户排行 and 收入构成. Rows past `limit` fold into one 其他 row so the
/// shares still add up to the whole.
struct OverviewRankedShares: Equatable {
    struct Row: Equatable, Identifiable {
        let id: String
        let label: String
        let amount: Int
        let share: Double
        let count: Int?
    }

    let rows: [Row]
    let total: Int

    init?(items: [(id: String, label: String, amount: Int, count: Int?)], limit: Int, foldsRemainder: Bool) {
        let positive = items.filter { $0.amount > 0 }.sorted {
            $0.amount == $1.amount ? $0.label < $1.label : $0.amount > $1.amount
        }
        let total = positive.reduce(0) { $0 + $1.amount }
        guard total > 0 else { return nil }
        let shown = positive.prefix(limit)
        var rows = shown.map {
            Row(id: $0.id, label: $0.label, amount: $0.amount, share: Double($0.amount) / Double(total), count: $0.count)
        }
        let rest = positive.dropFirst(limit)
        if foldsRemainder, !rest.isEmpty {
            let amount = rest.reduce(0) { $0 + $1.amount }
            rows.append(Row(id: "overview.other", label: String(localized: "其他"), amount: amount,
                            share: Double(amount) / Double(total), count: nil))
        }
        self.rows = rows
        self.total = total
    }

    /// Top-level income categories (`Income:Salary`, `Income:Bonus`…). The
    /// tree's top level is one row per category, already valued.
    static func income(_ statement: LedgerPeriodIncomeStatement?, limit: Int = 5) -> OverviewRankedShares? {
        guard let statement else { return nil }
        return OverviewRankedShares(
            items: statement.income.map { (id: $0.account, label: $0.alias ?? $0.label, amount: $0.amount, count: $0.txCount) },
            limit: limit, foldsRemainder: true)
    }

    /// The server ranks at most eight payees, so shares are of those eight,
    /// not of all spending, and nothing folds into 其他.
    static func payees(_ statement: LedgerPeriodIncomeStatement?, limit: Int = 5) -> OverviewRankedShares? {
        guard let statement else { return nil }
        return OverviewRankedShares(
            // The server files payee-less spending under one Chinese placeholder.
            items: statement.topPayees.map {
                (id: $0.payee, label: $0.payee == "（无商户）" ? String(localized: "未填商户") : $0.payee, amount: $0.amount, count: $0.txCount)
            },
            limit: limit, foldsRemainder: false)
    }
}

/// 币种分布: asset holdings grouped by their own currency, valued into the
/// page currency. Rows without a price path are left out and named, so the
/// shares never pretend a holding is worth zero. Nil with fewer than two
/// currencies, where there is nothing to compare.
struct OverviewCurrencyExposure: Equatable {
    struct Slice: Equatable, Identifiable {
        let currency: String
        let valuation: Int
        let share: Double
        var id: String { currency }
    }

    let slices: [Slice]
    let total: Int
    let unvaluedCurrencies: [String]

    /// `closing` takes the balances at the end of the page's period instead of
    /// the current ones. A row the server could not value at one end of the
    /// period is still counted when its closing valuation is there.
    init?(balances: [AccountBalance], closing: Bool = false) {
        var totals: [String: Int] = [:]
        var unvalued = Set<String>()
        for row in balances where row.account.hasPrefix("Assets:") {
            let amount = closing ? row.closingAmount ?? row.amount : row.amount
            let valuation = closing ? row.closingValuation ?? row.valuation : row.valuation
            let missing = closing ? (row.periodValuationMissing ?? false) && valuation == 0 : row.valuationMissing ?? false
            guard amount > 0 else { continue }
            if missing {
                unvalued.insert(row.currency)
            } else if valuation > 0 {
                totals[row.currency, default: 0] += valuation
            }
        }
        let total = totals.values.reduce(0, +)
        guard totals.count >= 2, total > 0 else { return nil }
        slices = totals.map { Slice(currency: $0.key, valuation: $0.value, share: Double($0.value) / Double(total)) }
            .sorted { $0.valuation == $1.valuation ? $0.currency < $1.currency : $0.valuation > $1.valuation }
        self.total = total
        unvaluedCurrencies = unvalued.subtracting(totals.keys).sorted()
    }
}
