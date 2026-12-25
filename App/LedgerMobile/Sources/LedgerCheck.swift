import Foundation

// 账本体检, as plain values and pure functions. The engine applies the rules
// (`server/internal/app/local_check.go`) and reports facts; this file words
// them for the page and for Pilot. It runs when the page is open, never on a
// schedule, and changes nothing by itself.

enum LedgerCheckKind: String, CaseIterable, Identifiable, Sendable {
    case assertion, recurring, duplicate, uncategorized, unusual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .assertion: String(localized: "断言对不上")
        case .recurring: String(localized: "周期账单没记")
        case .duplicate: String(localized: "可能记重了")
        case .uncategorized: String(localized: "还没分类")
        case .unusual: String(localized: "金额不寻常")
        }
    }

    var systemImage: String {
        switch self {
        case .assertion: "equal.circle"
        case .recurring: "repeat"
        case .duplicate: "square.on.square"
        case .uncategorized: "questionmark.circle"
        case .unusual: "exclamationmark.magnifyingglass"
        }
    }
}

struct LedgerCheckFinding: Decodable, Identifiable, Equatable, Sendable {
    struct Rule: Decodable, Equatable, Sendable {
        let id: String
        let name: String
    }

    /// A fingerprint of the content, the same on the next run.
    let id: String
    let kind: LedgerCheckKind
    let date: String
    let account: String
    let currency: String
    /// The asserted balance, or the amount the finding is about.
    let amount: Int
    /// The book's balance for an assertion, the usual amount for an unusual one.
    let compared: Int
    let transactions: [LedgerTransaction]
    let rule: Rule?
    let periods: [String]

    init(id: String, kind: LedgerCheckKind, date: String, account: String, currency: String, amount: Int,
         compared: Int = 0, transactions: [LedgerTransaction] = [], rule: Rule? = nil, periods: [String] = []) {
        self.id = id
        self.kind = kind
        self.date = date
        self.account = account
        self.currency = currency
        self.amount = amount
        self.compared = compared
        self.transactions = transactions
        self.rule = rule
        self.periods = periods
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, date, account, currency, amount, compared, transactions, rule, periods
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try values.decode(String.self, forKey: .kind)
        guard let kind = LedgerCheckKind(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: values, debugDescription: "unknown check \(raw)")
        }
        self.init(id: try values.decode(String.self, forKey: .id), kind: kind,
                  date: try values.decode(String.self, forKey: .date),
                  account: try values.decode(String.self, forKey: .account),
                  currency: try values.decode(String.self, forKey: .currency),
                  amount: try values.decode(Int.self, forKey: .amount),
                  compared: try values.decode(Int.self, forKey: .compared),
                  transactions: try values.decode([LedgerTransaction].self, forKey: .transactions),
                  rule: try values.decodeIfPresent(Rule.self, forKey: .rule),
                  periods: try values.decodeIfPresent([String].self, forKey: .periods) ?? [])
    }

    /// What the page calls it: the account, the bill or the payee.
    func title(label: (String) -> String) -> String {
        switch kind {
        case .assertion: label(account)
        case .recurring: rule?.name ?? label(account)
        case .duplicate, .uncategorized, .unusual: transactions.first.map(Self.name) ?? label(account)
        }
    }

    /// One line on what is wrong. `amounts` is off while amounts are hidden.
    func detail(amounts: Bool) -> String {
        let day = ImportDateText.day(date)
        switch kind {
        case .assertion:
            guard amounts else { return String(localized: "\(day)的断言和账面不一致") }
            return String(localized: "\(day)断言 \(money(amount))，账面 \(money(compared))")
        case .recurring:
            if !transactions.isEmpty { return String(localized: "\(day)到期，可能已经手动记过") }
            return periods.count > 1 ? String(localized: "\(day)起有 \(periods.count) 期没记") : String(localized: "\(day)到期还没记")
        case .duplicate:
            let days = transactions.map { ImportDateText.day($0.date) }
            guard let first = days.first, let last = days.last, first != last else {
                return String(localized: "\(day)有两笔同样的金额")
            }
            return String(localized: "\(first)和\(last)各有一笔同样的金额")
        case .uncategorized:
            return day
        case .unusual:
            return amounts ? String(localized: "\(day)，平时约 \(money(compared))") : String(localized: "\(day)，比平时高很多")
        }
    }

    /// The amount shown beside the row: the difference for an assertion.
    var shownAmount: String {
        kind == .assertion ? money(amount - compared) : money(abs(amount))
    }

    private func money(_ value: Int) -> String { MoneyText.format(minorUnits: value, currency: currency) }

    private static func name(_ transaction: LedgerTransaction) -> String {
        [transaction.payee, transaction.narration].first { !$0.isEmpty } ?? String(localized: "未命名交易")
    }

    /// The finding as one line for Pilot, naming the entries by file and line.
    func question(amounts: Bool) -> String {
        let entries = transactions.prefix(3).map { LedgerPilotSubject.reference($0, amounts: amounts) }.joined(separator: "；")
        switch kind {
        case .assertion:
            let numbers = amounts ? String(localized: "，断言 \(money(amount))，账面 \(money(compared))") : ""
            return String(localized: "断言对不上：\(account)，\(date)") + numbers
        case .recurring:
            let name = String((rule?.name ?? account).prefix(60))
            let waiting = String(localized: "周期账单没记：「\(name)」（id \(rule?.id ?? "")），从 \(date) 起 \(periods.count) 期")
            return entries.isEmpty ? waiting : waiting + String(localized: "，可能已手动记过：\(entries)")
        case .duplicate: return String(localized: "可能记重了：\(entries)")
        case .uncategorized: return String(localized: "还没分类：\(entries)")
        case .unusual: return String(localized: "金额不寻常：\(entries)")
        }
    }
}

struct LedgerCheckReport: Decodable, Equatable, Sendable {
    let today: String
    let since: String
    let checked: Int
    let findings: [LedgerCheckFinding]
    let counts: [String: Int]

    /// The findings by kind, without the dismissed ones and empty kinds.
    func groups(ignoring ignored: Set<String>) -> [(kind: LedgerCheckKind, findings: [LedgerCheckFinding])] {
        LedgerCheckKind.allCases.compactMap { kind in
            let shown = findings.filter { $0.kind == kind && !ignored.contains($0.id) }
            return shown.isEmpty ? nil : (kind, shown)
        }
    }

    /// How many of a kind the engine found beyond the ones it listed.
    func unlisted(_ kind: LedgerCheckKind) -> Int {
        max(0, (counts[kind.rawValue] ?? 0) - findings.filter { $0.kind == kind }.count)
    }
}

/// For navigation: a finding is its fingerprint.
extension LedgerCheckFinding: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the page sends to Pilot.
enum LedgerCheckQuestion {
    /// The page's link carries at most 4000 bytes.
    static let maximumBytes = 3_600

    static func fix(_ finding: LedgerCheckFinding, amounts: Bool) -> String {
        fix([finding], amounts: amounts)
    }

    /// As many findings as fit, one line each; Pilot reruns the check for the rest.
    static func fix(_ findings: [LedgerCheckFinding], amounts: Bool) -> String {
        let opening = findings.count == 1 ? String(localized: "帮我处理账本体检发现的这个问题：")
            : String(localized: "帮我逐条处理账本体检发现的 \(findings.count) 个问题：")
        let closing = String(localized: "先查证再改，拿不准的先问我。")
        var lines = [opening]
        var left = maximumBytes - opening.utf8.count - closing.utf8.count - 200
        for (index, finding) in findings.enumerated() {
            let line = "- " + finding.question(amounts: amounts)
            guard line.utf8.count < left else {
                lines.append(String(localized: "- 还有 \(findings.count - index) 个，用 check_ledger 查看"))
                break
            }
            left -= line.utf8.count + 1
            lines.append(line)
        }
        return (lines + [closing]).joined(separator: "\n")
    }
}

/// The findings marked 不是问题, by ledger, on this device.
struct LedgerCheckDismissals {
    static let maximum = 500
    let defaults: UserDefaults
    let ledgerID: String

    private var key: String { "ledger.check.dismissed." + ledgerID }

    var ids: [String] { defaults.stringArray(forKey: key) ?? [] }

    func dismiss(_ id: String) {
        defaults.set(Array((ids.filter { $0 != id } + [id]).suffix(Self.maximum)), forKey: key)
    }

    func restore() { defaults.removeObject(forKey: key) }
}
