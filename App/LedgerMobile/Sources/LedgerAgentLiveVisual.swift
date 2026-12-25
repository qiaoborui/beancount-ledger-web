import Foundation

/// Live artifacts: blocks that carry a read-only BQL `query` instead of the
/// numbers themselves. The app runs the queries each time the page is drawn,
/// so a pinned chart on the overview stays current, and fills the results in
/// as the static block the model would have written. The decoder never sees
/// a query: this runs first, on the JSON.
///
/// Queries may use the app's time range, the one the overview and the other
/// pages follow, through placeholders: `{start}` and `{end}` (exclusive) are
/// the range, `{prev_start}` and `{prev_end}` the one before it, `{today}` is
/// today; each expands to a quoted date. `{period}` in any text is the
/// range's name, such as 2026年12月.
///
/// - chart: `query`, `x` (the label column), `y` (a column, or a list of
///   columns or `{column, name, …series options}`), `by` (a column that
///   splits rows into series). Unset, `x` is the first text column and `y`
///   every numeric one.
/// - ranking, treemap: `query`, `label` and `value` columns.
/// - heatmap: `query`, `date` and `value` columns.
/// - table: `query`; `columns` titles the result's columns in order.
/// - stats: each item may have `query` (its value is the first number of the
///   first row) and `compare` (the same for the period before, giving the
///   delta). `negate` flips the sign.
///
/// The result says what its numbers are, so units follow it rather than what
/// the model wrote: a count drops the page's 元, `value` columns are in the
/// app's valuation currency, and rows split by `currency` take their own.
///
/// A query that fails becomes a callout saying so; the rest of the page draws.
enum LedgerAgentLiveVisual {
    /// The app's time range, as the queries see it.
    struct Period: Equatable, Sendable {
        var start: String
        var end: String
        var previousStart: String
        var previousEnd: String
        var today: String
        var label: String

        init(start: String, end: String, previousStart: String, previousEnd: String, today: String, label: String) {
            self.start = start
            self.end = end
            self.previousStart = previousStart
            self.previousEnd = previousEnd
            self.today = today
            self.label = label
        }

        /// A month, quarter or year goes back one of itself; a custom range by
        /// its own length.
        init(range: LedgerDateRange, now: Date = Date()) {
            let previous: LedgerDateRange
            if range.preset == .custom {
                let calendar = Calendar(identifier: .gregorian)
                let days = (calendar.dateComponents([.day], from: range.startDate, to: range.endDate).day ?? 0) + 1
                let end = calendar.date(byAdding: .day, value: -1, to: range.startDate) ?? range.startDate
                let start = calendar.date(byAdding: .day, value: -(days - 1), to: end) ?? end
                previous = .custom(start: start, end: end)
            } else {
                previous = range.shifted(by: -1)
            }
            self.init(start: range.start, end: range.queryEndExclusive, previousStart: previous.start,
                      previousEnd: previous.queryEndExclusive, today: LedgerDateRange.today(now: now),
                      label: range.displayTitle)
        }
    }

    /// Queries one page may run.
    static let maximumQueries = 40
    /// Series one chart query may split into.
    static let maximumSeries = 8

    // MARK: Detection

    /// Whether a visual's JSON has a block or stat that queries the ledger.
    static func isLive(json: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return false }
        return isLive(object)
    }

    static func isLive(_ visual: [String: Any]) -> Bool {
        blocks(of: visual).contains(where: isLiveBlock)
    }

    /// Whether a visual's queries read the app's time range.
    static func followsPeriod(json: String) -> Bool {
        ["{start}", "{end}", "{prev_start}", "{prev_end}", "{period}"].contains { json.contains($0) }
    }

    private static func isLiveBlock(_ block: [String: Any]) -> Bool {
        if query(block) != nil { return true }
        if let items = block["items"] as? [[String: Any]], items.contains(where: { query($0) != nil }) { return true }
        return children(of: block).contains(where: isLiveBlock)
    }

    private static func blocks(of container: [String: Any]) -> [[String: Any]] {
        container["blocks"] as? [[String: Any]] ?? []
    }

    private static func children(of block: [String: Any]) -> [[String: Any]] {
        var all = blocks(of: block)
        for tab in block["tabs"] as? [[String: Any]] ?? [] { all += blocks(of: tab) }
        return all
    }

    private static func query(_ object: [String: Any]) -> String? {
        guard let text = object["query"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    // MARK: Placeholders

    /// The query with its placeholders as quoted dates. A placeholder the
    /// model quoted itself is not quoted twice.
    static func expand(query: String, period: Period) -> String {
        var text = query
        for (name, value) in [("prev_start", period.previousStart), ("prev_end", period.previousEnd),
                              ("start", period.start), ("end", period.end), ("today", period.today)] {
            text = text.replacingOccurrences(of: "'{\(name)}'", with: "'\(value)'")
                .replacingOccurrences(of: "\"{\(name)}\"", with: "'\(value)'")
                .replacingOccurrences(of: "{\(name)}", with: "'\(value)'")
        }
        return text
    }

    private static func expand(text: String, period: Period) -> String {
        text.replacingOccurrences(of: "{period}", with: period.label)
            .replacingOccurrences(of: "{today}", with: period.today)
    }

    // MARK: Resolving

    /// The visual's JSON with every query run and its results filled in, or
    /// the JSON unchanged when it has none.
    @MainActor
    static func resolve(json: String, period: Period,
                        run: @escaping @MainActor (String) async throws -> BQLResult) async -> String {
        guard var object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return json }
        object = expandingText(object, period: period) as? [String: Any] ?? object
        var runner = Runner(period: period, unit: object["unit"] as? String, run: run)
        object["blocks"] = await runner.resolve(blocks(of: object))
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return json }
        return text
    }

    /// `{period}` and `{today}` in every string but the queries.
    private static func expandingText(_ value: Any, period: Period, key: String? = nil) -> Any {
        switch value {
        case let text as String:
            return key == "query" || key == "compare" ? text : expand(text: text, period: period)
        case let array as [Any]:
            return array.map { expandingText($0, period: period) }
        case let object as [String: Any]:
            var copy: [String: Any] = [:]
            for (key, value) in object { copy[key] = expandingText(value, period: period, key: key) }
            return copy
        default:
            return value
        }
    }

    @MainActor
    private struct Runner {
        let period: Period
        /// The page's unit, which blocks without their own inherit.
        let unit: String?
        let run: @MainActor (String) async throws -> BQLResult
        var count = 0

        init(period: Period, unit: String?, run: @escaping @MainActor (String) async throws -> BQLResult) {
            self.period = period
            self.unit = unit
            self.run = run
        }

        mutating func table(_ query: String) async throws -> Table {
            count += 1
            guard count <= LedgerAgentLiveVisual.maximumQueries else {
                throw LiveError(String(localized: "这一页的查询太多了"))
            }
            let expanded = LedgerAgentLiveVisual.expand(query: query, period: period)
            guard LedgerAgentArtifactHTML.allows(query: expanded) else {
                throw LiveError(String(localized: "只能用 SELECT、BALANCES 或 JOURNAL 查询"))
            }
            return Table(try await run(expanded), query: expanded, pageUnit: unit)
        }

        mutating func resolve(_ blocks: [[String: Any]]) async -> [[String: Any]] {
            var out: [[String: Any]] = []
            for block in blocks { out.append(await resolve(block)) }
            return out
        }

        mutating func resolve(_ block: [String: Any]) async -> [String: Any] {
            var block = block
            if let blocks = block["blocks"] as? [[String: Any]] { block["blocks"] = await resolve(blocks) }
            if let tabs = block["tabs"] as? [[String: Any]] {
                var resolved: [[String: Any]] = []
                for var tab in tabs {
                    tab["blocks"] = await resolve(LedgerAgentLiveVisual.blocks(of: tab))
                    resolved.append(tab)
                }
                block["tabs"] = resolved
            }
            let type = (block["type"] as? String)?.lowercased() ?? ""
            do {
                if ["stats", "stat", "kpi"].contains(type) {
                    return try await stats(block)
                }
                guard let query = LedgerAgentLiveVisual.query(block) else { return block }
                let table = try await table(query)
                block.removeValue(forKey: "query")
                switch type {
                case "chart": return try LedgerAgentLiveVisual.chart(block, table)
                case "ranking", "rank", "bars", "treemap", "tree": return try LedgerAgentLiveVisual.items(block, table)
                case "heatmap", "calendar": return try LedgerAgentLiveVisual.heatmap(block, table)
                case "table": return try LedgerAgentLiveVisual.table(block, table)
                default: throw LiveError(String(localized: "\(type) 块不能写 query"))
                }
            } catch {
                return LedgerAgentLiveVisual.failure(block, error)
            }
        }

        private mutating func stats(_ block: [String: Any]) async throws -> [String: Any] {
            var block = block
            var items: [[String: Any]] = []
            for var item in block["items"] as? [[String: Any]] ?? [] {
                let sign: Double = (item["negate"] as? Bool) == true ? -1 : 1
                if let query = LedgerAgentLiveVisual.query(item) {
                    let result = try await table(query)
                    let value = (result.firstNumber ?? 0) * sign
                    if let column = result.firstNumericColumn {
                        item["unit"] = result.unit(of: column, own: item["unit"] as? String)
                    }
                    item["value"] = value
                    if let compare = item["compare"] as? String, !compare.isEmpty,
                       let base = try await table(compare).firstNumber.map({ $0 * sign }), base != 0 {
                        item["delta"] = (value - base) / abs(base)
                    }
                }
                for key in ["query", "compare", "negate"] { item.removeValue(forKey: key) }
                items.append(item)
            }
            block["items"] = items
            return block
        }
    }

    // MARK: Results

    struct LiveError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// A result as plain values: money in yuan, the rest as the engine gave it.
    struct Table {
        var columns: [String]
        var numeric: [Bool]
        var rows: [[BQLCell]]
        private let money: [Bool]
        /// The currency the money columns are in, when the query tells.
        private let currency: String?
        private let pageUnit: String?
        /// Whether money is converted to one currency rather than as booked.
        let isValued: Bool

        init(_ result: BQLResult, query: String = "", pageUnit: String? = nil) {
            self.pageUnit = pageUnit
            isValued = Self.selects("value", in: query)
            currency = Self.currency(query: query, valuation: result.valuationCurrency)
            columns = result.columns.map(\.name)
            numeric = result.columns.map(\.isNumeric)
            let money = result.columns.map { $0.type == "money" }
            self.money = money
            rows = result.rows.map { row in
                row.enumerated().map { index, cell in
                    if index < money.count, money[index], case let .number(cents) = cell { return .number(cents / 100) }
                    return cell
                }
            }
        }

        /// `value` is converted to the valuation currency; `amount` is in the
        /// posting's own, known when the query keeps to one.
        private static func currency(query: String, valuation: String) -> String? {
            switch (selects("value", in: query), selects("amount", in: query)) {
            case (true, false): return valuation.isEmpty ? nil : valuation
            case (false, true):
                let filters = query.matches(of: /(?i)\bcurrency\s*=\s*['"]([A-Z][A-Z0-9._-]*)['"]/)
                return filters.count == 1 ? String(filters[0].output.1).uppercased() : nil
            default: return nil
            }
        }

        /// Whether a query's select list reads a field.
        private static func selects(_ field: String, in query: String) -> Bool {
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            let end = query.range(of: #"\bfrom\b"#, options: options)?.lowerBound ?? query.endIndex
            // An alias, as in sum(amount) AS value, is a name and not a field.
            let list = String(query[..<end]).replacingOccurrences(of: #"\bas\s+\w+"#, with: "", options: options)
            return list.range(of: #"\b"# + field + #"\b"#, options: options) != nil
        }

        /// The unit to write on a block or series drawn from a column, or nil
        /// to leave it to what the page says. `own` is what the model wrote.
        func unit(of column: Int, own: String?) -> String? {
            let written = own ?? pageUnit
            let code = written.flatMap(LedgerAgentVisual.currencyCode(unit:))
            guard money.indices.contains(column), money[column] else { return code == nil ? own : "" }
            // A unit that is not a currency, such as 元/天, is the model's to say.
            guard let currency, written == nil || (code != nil && code != currency) else { return own }
            return LedgerAgentVisual.unit(currency: currency)
        }

        /// Whether a column holds each row's currency.
        func isCurrency(_ column: Int) -> Bool {
            columns.indices.contains(column) && columns[column].caseInsensitiveCompare("currency") == .orderedSame
        }

        func isMoney(_ column: Int) -> Bool { money.indices.contains(column) && money[column] }

        func index(of name: Any?, numeric wanted: Bool) throws -> Int {
            if let name = name as? String {
                guard let index = columns.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw LiveError(String(localized: "查询结果里没有 \(name) 这一列"))
                }
                return index
            }
            guard let index = columns.indices.first(where: { numeric[$0] == wanted }) else {
                throw LiveError(wanted ? String(localized: "查询结果里没有数字列") : String(localized: "查询结果里没有文字列"))
            }
            return index
        }

        func number(_ row: [BQLCell], _ index: Int) -> Double? {
            guard row.indices.contains(index) else { return nil }
            return row[index].numberValue
        }

        func text(_ row: [BQLCell], _ index: Int) -> String {
            row.indices.contains(index) ? row[index].plainText : ""
        }

        var firstNumericColumn: Int? { numeric.firstIndex(of: true) }

        var firstNumber: Double? {
            guard let row = rows.first else { return nil }
            return row.indices.first { numeric.indices.contains($0) && numeric[$0] }.flatMap { number(row, $0) }
                ?? row.lazy.compactMap(\.numberValue).first
        }
    }

    /// Values that are all zero or less, as income is in the ledger, are
    /// drawn as positive amounts.
    private static func positive(_ values: [Double]) -> [Double] {
        values.allSatisfy { $0 <= 0 } ? values.map { -$0 } : values
    }

    /// An account path as its last part, the way the app names categories.
    static func label(_ raw: String) -> String {
        let roots = ["Assets:", "Liabilities:", "Equity:", "Income:", "Expenses:"]
        guard roots.contains(where: raw.hasPrefix), let last = raw.split(separator: ":").last else { return raw }
        return String(last)
    }

    private static func link(_ raw: String) -> String? {
        let roots = ["Assets:", "Liabilities:", "Equity:", "Income:", "Expenses:"]
        guard roots.contains(where: raw.hasPrefix) else { return nil }
        return "ledger://accounts?account=" + raw
    }

    /// yyyy-MM as 11月, with the year when the labels span more than one.
    static func monthLabels(_ labels: [String]) -> [String] {
        let pattern = /^(\d{4})-(\d{2})$/
        let parts = labels.map { $0.wholeMatch(of: pattern) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return labels }
        let years = Set(parts.compactMap { $0.map { String($0.output.1) } })
        return parts.compactMap { match in
            guard let match, let month = Int(match.output.2) else { return nil }
            return years.count > 1 ? "\(match.output.1.suffix(2))/\(month)" : LedgerDateLabel.month(number: month)
        }
    }

    private static func failure(_ block: [String: Any], _ error: Error) -> [String: Any] {
        var callout: [String: Any] = ["type": "callout", "tone": "warn",
                                      "text": String(localized: "这块数据没查出来：\(error.localizedDescription)")]
        if let title = block["title"] as? String { callout["title"] = title }
        return callout
    }

    private static func empty(_ block: [String: Any]) -> [String: Any] {
        var note: [String: Any] = ["type": "callout", "tone": "info", "text": String(localized: "这段时间没有数据")]
        if let title = block["title"] as? String { note["title"] = title }
        return note
    }

    static func chart(_ block: [String: Any], _ table: Table) throws -> [String: Any] {
        guard !table.rows.isEmpty else { return empty(block) }
        var block = block
        let x = try table.index(of: block["x"], numeric: false)
        var labels: [String] = []
        for row in table.rows where !labels.contains(table.text(row, x)) { labels.append(table.text(row, x)) }
        // Months and days read left to right however the query ordered them,
        // as a trend's LIMIT often needs ORDER BY month DESC.
        if labels.allSatisfy({ $0.wholeMatch(of: /\d{4}-\d{2}(-\d{2})?/) != nil }) { labels.sort() }
        var series: [[String: Any]] = []
        if let by = block["by"] {
            let split = try table.index(of: by, numeric: false)
            let y = try table.index(of: (block["y"] as? String), numeric: true)
            var groups: [String: [String: Double]] = [:]
            var order: [String] = []
            for row in table.rows {
                let name = label(table.text(row, split))
                if groups[name] == nil { order.append(name) }
                groups[name, default: [:]][table.text(row, x), default: 0] += table.number(row, y) ?? 0
            }
            let ranked = order.sorted { abs(groups[$0]!.values.reduce(0, +)) > abs(groups[$1]!.values.reduce(0, +)) }
            for name in ranked.prefix(maximumSeries) {
                var entry: [String: Any] = ["name": name, "values": positive(labels.map { groups[name]?[$0] ?? 0 })]
                // Amounts split by currency are each in their own.
                if table.isCurrency(split), table.isMoney(y), !table.isValued {
                    entry["unit"] = LedgerAgentVisual.unit(currency: name)
                }
                series.append(entry)
            }
            block["unit"] = table.unit(of: y, own: block["unit"] as? String)
        } else {
            var specs: [[String: Any]]
            switch block["y"] {
            case let name as String: specs = [["column": name]]
            case let list as [Any]: specs = list.map { ($0 as? [String: Any]) ?? ["column": $0] }
            default: specs = table.columns.indices.filter { table.numeric[$0] && $0 != x }.map { ["column": table.columns[$0]] }
            }
            guard !specs.isEmpty else { throw LiveError(String(localized: "查询结果里没有数字列")) }
            for var spec in specs.prefix(maximumSeries) {
                let index = try table.index(of: spec["column"], numeric: true)
                var sums: [String: Double] = [:]
                for row in table.rows { sums[table.text(row, x), default: 0] += table.number(row, index) ?? 0 }
                spec["values"] = positive(labels.map { sums[$0] ?? 0 })
                if spec["name"] == nil { spec["name"] = table.columns[index] }
                spec["unit"] = table.unit(of: index, own: spec["unit"] as? String ?? block["unit"] as? String)
                spec.removeValue(forKey: "column")
                series.append(spec)
            }
        }
        block["labels"] = monthLabels(labels.map(label))
        block["series"] = series
        for key in ["x", "y", "by"] { block.removeValue(forKey: key) }
        return block
    }

    static func items(_ block: [String: Any], _ table: Table) throws -> [String: Any] {
        guard !table.rows.isEmpty else { return empty(block) }
        var block = block
        let labelIndex = try table.index(of: block["label"], numeric: false)
        let valueIndex = try table.index(of: block["value"], numeric: true)
        let values = positive(table.rows.map { table.number($0, valueIndex) ?? 0 })
        block["items"] = zip(table.rows, values).map { row, value -> [String: Any] in
            let raw = table.text(row, labelIndex)
            var item: [String: Any] = ["label": label(raw), "value": value]
            if let link = link(raw) { item["link"] = link }
            return item
        }
        block["unit"] = table.unit(of: valueIndex, own: block["unit"] as? String)
        for key in ["label", "value"] { block.removeValue(forKey: key) }
        return block
    }

    static func heatmap(_ block: [String: Any], _ table: Table) throws -> [String: Any] {
        guard !table.rows.isEmpty else { return empty(block) }
        var block = block
        let dateIndex = try table.index(of: block["date"], numeric: false)
        let valueIndex = try table.index(of: block["value"], numeric: true)
        let raw = table.rows.map { table.number($0, valueIndex) ?? 0 }
        // A diverging map keeps its signs; spending alone reads as positive.
        let values = (block["scale"] as? String) == "diverging" ? raw : positive(raw)
        block["days"] = zip(table.rows, values).map { row, value in
            ["date": String(table.text(row, dateIndex).prefix(10)), "value": value] as [String: Any]
        }
        block["unit"] = table.unit(of: valueIndex, own: block["unit"] as? String)
        for key in ["date", "value"] { block.removeValue(forKey: key) }
        return block
    }

    static func table(_ block: [String: Any], _ table: Table) throws -> [String: Any] {
        guard !table.rows.isEmpty else { return empty(block) }
        var block = block
        if block["columns"] == nil { block["columns"] = table.columns }
        block["rows"] = table.rows.map { row in
            row.indices.map { index -> String in
                if table.numeric.indices.contains(index), table.numeric[index], let number = table.number(row, index) {
                    return table.isMoney(index) ? String(format: "%.2f", number) : LedgerAgentVisual.plain(number)
                }
                return label(table.text(row, index))
            }
        }
        return block
    }
}
