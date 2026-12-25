import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// 汇率与价格: `price` directives the app writes, one file per year.
//
//     2026-12-24 price USD 7.0449 CNY
//
// Exchange rates come from Frankfurter; prices of anything else are typed in.
// The app keeps to its own files, so a `prices.bean` that a script maintains
// is only read.

/// One `price` directive.
struct LedgerPriceEntry: Equatable, Sendable {
    /// yyyy-MM-dd.
    let date: String
    let commodity: String
    /// Plain decimal, as written.
    let amount: String
    let currency: String

    struct Key: Hashable, Sendable {
        let date: String
        let commodity: String
        let currency: String
    }

    var key: Key { Key(date: date, commodity: commodity, currency: currency) }
    var directive: String { "\(date) price \(commodity) \(amount) \(currency)" }

    init(date: String, commodity: String, amount: String, currency: String) {
        self.date = date
        self.commodity = commodity
        self.amount = amount
        self.currency = currency
    }

    /// Nil for any other line, a line with metadata or an unusual amount.
    init?(line: String) {
        let pattern = #/(\d{4}-\d{2}-\d{2})\s+price\s+([A-Z][A-Z0-9'._-]*)\s+([+-]?[\d,]*\.?\d+)\s+([A-Z][A-Z0-9'._-]*)\s*(?:;.*)?/#
        guard line.contains("price"), let match = line.wholeMatch(of: pattern) else { return nil }
        self.init(date: String(match.1), commodity: String(match.2), amount: String(match.3), currency: String(match.4))
    }

    /// What a person typed, checked; nil when Beancount would refuse it.
    static func validated(date: String, commodity: String, amount: String, currency: String) -> LedgerPriceEntry? {
        let commodity = commodity.trimmingCharacters(in: .whitespaces).uppercased()
        let currency = currency.trimmingCharacters(in: .whitespaces).uppercased()
        let number = amount.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        let symbol = #/[A-Z](?:[A-Z0-9'._-]{0,22}[A-Z0-9])?/#
        guard commodity != currency, commodity.wholeMatch(of: symbol) != nil, currency.wholeMatch(of: symbol) != nil,
              LedgerEventDay.number(date) != nil, number.wholeMatch(of: #/\d{1,12}(?:\.\d{1,12})?/#) != nil,
              let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        return LedgerPriceEntry(date: date, commodity: commodity, amount: number, currency: currency)
    }
}

/// A year of prices as the app writes it.
struct LedgerPricesFile: Equatable, Sendable {
    static let directory = "prices"
    // Ledger content, not UI text.
    static let header = "; BeanPilot 写入的汇率和价格。"

    private(set) var entries: [LedgerPriceEntry]

    init(entries: [LedgerPriceEntry] = []) {
        var byKey: [LedgerPriceEntry.Key: LedgerPriceEntry] = [:]
        for entry in entries { byKey[entry.key] = entry }
        self.entries = byKey.values.sorted {
            ($0.date, $0.commodity, $0.currency) < ($1.date, $1.commodity, $1.currency)
        }
    }

    /// Nil when the text holds anything besides prices and the header, i.e.
    /// someone edited it by hand and rewriting it would lose their lines.
    init?(text: String) {
        var entries: [LedgerPriceEntry] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.allSatisfy(\.isWhitespace) || line == Self.header { continue }
            guard let entry = LedgerPriceEntry(line: line), entry.directive == line else { return nil }
            entries.append(entry)
        }
        self.init(entries: entries)
    }

    var text: String { ([Self.header] + entries.map(\.directive)).joined(separator: "\n") + "\n" }

    static func path(year: String) -> String { "\(directory)/\(year).bean" }

    /// Whether `path` is one of the app's files, in either ledger layout.
    static func owns(_ path: String) -> Bool {
        path.wholeMatch(of: #/(?:beanpilot/)?prices/\d{4}\.bean/#) != nil
    }

    /// Two devices' versions as one: prices added on either side stay, one
    /// removed on either side goes, and ours wins where both changed one.
    static func merged(base: LedgerPricesFile, ours: LedgerPricesFile, theirs: LedgerPricesFile) -> LedgerPricesFile {
        func table(_ file: LedgerPricesFile) -> [LedgerPriceEntry.Key: LedgerPriceEntry] {
            Dictionary(uniqueKeysWithValues: file.entries.map { ($0.key, $0) })
        }
        let base = table(base), ours = table(ours), theirs = table(theirs)
        return LedgerPricesFile(entries: Set(ours.keys).union(theirs.keys).compactMap { key in
            ours[key] == base[key] ? theirs[key] : ours[key]
        })
    }
}

/// What the user chose for one ledger on this device.
struct LedgerExchangeRateSettings: Codable, Equatable, Sendable {
    /// Off until the user has looked at the currencies.
    var automatic = false
    /// Currencies left out, so one added to the ledger later is included.
    var excluded: Set<String> = []
    /// The device day of the last complete update.
    var updatedOn: String?

    private static func key(_ ledgerID: UUID) -> String { "ledger.exchange-rates." + ledgerID.uuidString.lowercased() }

    static func load(_ ledgerID: UUID, from defaults: UserDefaults = .standard) -> LedgerExchangeRateSettings {
        defaults.data(forKey: key(ledgerID)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .init()
    }

    func save(_ ledgerID: UUID, to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(ledgerID))
    }

    /// The ledger's foreign currencies. Points, funds and stocks are not ISO
    /// currencies; a ticker spelled like one is for the user to leave out.
    static func currencies(in commodities: [String], target: String) -> [String] {
        let known = Set(Locale.commonISOCurrencyCodes)
        return Set(commodities).filter { $0 != target && known.contains($0) }.sorted()
    }
}

enum LedgerExchangeRateError: LocalizedError, Equatable {
    case unavailable([String])
    case invalidPrice
    case editedByHand(String)

    var errorDescription: String? {
        switch self {
        case let .unavailable(currencies):
            String(localized: "没有取到 \(currencies.joined(separator: String(localized: "、"))) 的汇率，请稍后再试。")
        case .invalidPrice: String(localized: "请检查代码、价格和日期。")
        case let .editedByHand(path): String(localized: "\(path) 里有手写的内容，App 不会改动它。请把这些内容移到别的文件。")
        }
    }
}

/// Reference rates of central banks, from Frankfurter. The request carries two
/// currency codes and nothing else about the ledger.
struct LedgerExchangeRateClient: Sendable {
    static let endpoint = URL(string: "https://api.frankfurter.dev/v2/rates")!

    private struct Row: Decodable {
        let date: String
        let base: String
        let quote: String
        let rate: Double
    }

    var load: @Sendable (URL) async throws -> Data = { url in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    func rate(_ currency: String, in target: String) async throws -> LedgerPriceEntry {
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "base", value: currency), URLQueryItem(name: "quotes", value: target)]
        return try Self.entry(from: try await load(components.url!), currency: currency, target: target)
    }

    /// The rate keeps the source's own date, so a weekend adds no price.
    static func entry(from data: Data, currency: String, target: String) throws -> LedgerPriceEntry {
        let rows = try JSONDecoder().decode([Row].self, from: data)
        guard let row = rows.first(where: { $0.base == currency && $0.quote == target }), row.rate.isFinite,
              let decimal = Decimal(string: "\(row.rate)", locale: Locale(identifier: "en_US_POSIX")),
              let entry = LedgerPriceEntry.validated(date: row.date, commodity: currency,
                                                     amount: NSDecimalNumber(decimal: decimal).stringValue, currency: target)
        else { throw URLError(.cannotParseResponse) }
        return entry
    }

    /// One request after another: a ledger has a handful of currencies, and
    /// the public service limits bursts.
    func rates(_ currencies: [String], in target: String) async throws -> (entries: [LedgerPriceEntry], failed: [String]) {
        var entries: [LedgerPriceEntry] = [], failed: [String] = []
        for currency in currencies {
            do { entries.append(try await rate(currency, in: target)) } catch {
                try Task.checkCancellation()
                failed.append(currency)
            }
        }
        return (entries, failed)
    }
}
