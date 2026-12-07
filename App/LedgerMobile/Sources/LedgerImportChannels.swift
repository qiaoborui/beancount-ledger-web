import Foundation

/// One bill import channel, as data. `LedgerImportChannelRegistry` is the
/// app's only list of channels: the 导入 page, the import picker, the new
/// ledger's imports card, the widgets and the configuration files a new
/// ledger starts with all read it. Adding or closing a channel changes that
/// data, never a view.
///
/// A channel is parsed either by the embedded LedgerCore engine (`csv` nil;
/// the id must be one LedgerCore knows) or, when it declares a `csv` format,
/// on the device by `LedgerCSVImportParser`, so a new CSV channel needs no
/// engine change and works offline.
struct LedgerImportChannel: Codable, Identifiable, Hashable, Sendable {
    /// Behaviour a channel offers beyond parsing a bill.
    enum Capability: String, Codable, Hashable, Sendable {
        /// Its archived statements carry bank post dates that older wallet
        /// entries can take (`PostDateBackfillView`).
        case postDateBackfill
        /// The 基金 9.99 → 10.00 补差 parse option applies to it.
        case fundRounding
    }

    /// What the new ledger's imports card does with the channel.
    struct Setup: Codable, Hashable, Sendable {
        /// Position on the imports card.
        var order: Int
        /// Written when the person picks no channel at all.
        var isDefault = false
        /// The configuration file the ledger starts with; nil writes none.
        var template: Template?
    }

    /// A configuration file for a LedgerCore channel. `kind` picks the
    /// generator; the statement kind fills its fields from the account the
    /// ledger opens under `accountRoot` whose path contains one of
    /// `accountMarks` (else the first under the root).
    struct Template: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Hashable, Sendable { case alipay, wechat, meituan, statement }
        var kind: Kind
        var path: String
        var title = ""
        var accountRoot = ""
        var accountMarks: [String] = []
        /// The currency when the ledger opens no matching account.
        var fallbackCurrency: String?
    }

    static let genericImage = "doc.text"

    let id: String
    var label: String
    var compactLabel: String
    var systemImage = LedgerImportChannel.genericImage
    var detail = ""
    var extensions: [String] = [".csv"]
    /// A closed channel is not offered for new imports; its archived bills
    /// stay listed, marked 渠道已移除.
    var enabled = true
    var capabilities: Set<Capability> = []
    var setup: Setup?
    /// Parsed on the device with this format instead of by LedgerCore.
    var csv: LedgerCSVImportFormat?

    init(id: String, label: String, compactLabel: String? = nil, systemImage: String = LedgerImportChannel.genericImage,
         detail: String = "", extensions: [String] = [".csv"], enabled: Bool = true,
         capabilities: Set<Capability> = [], setup: Setup? = nil, csv: LedgerCSVImportFormat? = nil) {
        self.id = id
        self.label = label
        self.compactLabel = compactLabel ?? label
        self.systemImage = systemImage
        self.detail = detail
        self.extensions = extensions
        self.enabled = enabled
        self.capabilities = capabilities
        self.setup = setup
        self.csv = csv
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        compactLabel = try container.decodeIfPresent(String.self, forKey: .compactLabel) ?? label
        systemImage = try container.decodeIfPresent(String.self, forKey: .systemImage) ?? Self.genericImage
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        extensions = try container.decodeIfPresent([String].self, forKey: .extensions) ?? [".csv"]
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        capabilities = try container.decodeIfPresent(Set<Capability>.self, forKey: .capabilities) ?? []
        setup = try container.decodeIfPresent(Setup.self, forKey: .setup)
        csv = try container.decodeIfPresent(LedgerCSVImportFormat.self, forKey: .csv)
    }

    func has(_ capability: Capability) -> Bool { capabilities.contains(capability) }

    /// Parsed on the device rather than by LedgerCore.
    var parsesOnDevice: Bool { csv != nil }

    /// The picker's description of the channel.
    var info: LedgerImportProviderInfo {
        LedgerImportProviderInfo(id: id, label: label, detail: detail, extensions: extensions,
                                 accept: extensions.joined(separator: ","),
                                 engine: parsesOnDevice ? "device-csv" : nil)
    }

    /// A channel the registry does not list (or lists as closed): shown with
    /// the generic icon and its raw id, never dropped.
    static func removed(_ id: String) -> LedgerImportChannel {
        LedgerImportChannel(id: id, label: id.isEmpty ? String(localized: "其他渠道") : id, enabled: false)
    }
}

/// The columns of a CSV bill the device parses itself. Column names are
/// matched exactly after trimming; the header is the first row that has
/// every column in `header`.
struct LedgerCSVImportFormat: Codable, Hashable, Sendable {
    /// Columns that identify the bill; also used to recognise a file.
    var header: [String]
    var date: String
    var dateFormats = ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyyMMdd"]
    /// One signed amount column; or `outflow` / `inflow` columns instead.
    var amount: String?
    var outflow: String?
    var inflow: String?
    /// For `amount`: a negative value is money leaving the account.
    var negativeIsOutflow = true
    var payee: String?
    var narration: String?
    var currency: String?
    /// The ledger account the bill belongs to: the first open account under
    /// `accountRoot` whose path contains one of `accountMarks`. None found
    /// leaves the funding account for the review to set.
    var accountRoot: String?
    var accountMarks: [String] = []

    init(header: [String], date: String, amount: String? = nil, outflow: String? = nil, inflow: String? = nil,
         negativeIsOutflow: Bool = true, payee: String? = nil, narration: String? = nil, currency: String? = nil,
         accountRoot: String? = nil, accountMarks: [String] = []) {
        self.header = header
        self.date = date
        self.amount = amount
        self.outflow = outflow
        self.inflow = inflow
        self.negativeIsOutflow = negativeIsOutflow
        self.payee = payee
        self.narration = narration
        self.currency = currency
        self.accountRoot = accountRoot
        self.accountMarks = accountMarks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        header = try container.decode([String].self, forKey: .header)
        date = try container.decode(String.self, forKey: .date)
        if let formats = try container.decodeIfPresent([String].self, forKey: .dateFormats), !formats.isEmpty {
            dateFormats = formats
        }
        amount = try container.decodeIfPresent(String.self, forKey: .amount)
        outflow = try container.decodeIfPresent(String.self, forKey: .outflow)
        inflow = try container.decodeIfPresent(String.self, forKey: .inflow)
        negativeIsOutflow = try container.decodeIfPresent(Bool.self, forKey: .negativeIsOutflow) ?? true
        payee = try container.decodeIfPresent(String.self, forKey: .payee)
        narration = try container.decodeIfPresent(String.self, forKey: .narration)
        currency = try container.decodeIfPresent(String.self, forKey: .currency)
        accountRoot = try container.decodeIfPresent(String.self, forKey: .accountRoot)
        accountMarks = try container.decodeIfPresent([String].self, forKey: .accountMarks) ?? []
    }
}

/// The app's import channels. `current` is what every screen reads;
/// `builtIn` is the data shipped with the app.
struct LedgerImportChannelRegistry: Codable, Equatable, Sendable {
    var channels: [LedgerImportChannel]

    init(channels: [LedgerImportChannel]) {
        var seen = Set<String>()
        // A repeated id keeps its first entry, so a lookup is never ambiguous.
        self.channels = channels.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(channels: try container.decode([LedgerImportChannel].self, forKey: .channels))
    }

    /// A registry from JSON: `{"channels": [...]}`.
    static func decode(_ data: Data) throws -> LedgerImportChannelRegistry {
        try JSONDecoder().decode(LedgerImportChannelRegistry.self, from: data)
    }

    static let current = builtIn

    /// Every listed channel, open or closed.
    func channel(_ id: String?) -> LedgerImportChannel? {
        guard let id, !id.isEmpty else { return nil }
        return channels.first { $0.id == id }
    }

    /// An open channel; nil for a closed or unknown id.
    func enabledChannel(_ id: String?) -> LedgerImportChannel? {
        channel(id).flatMap { $0.enabled ? $0 : nil }
    }

    /// What a stored id is shown as: its open channel, else a removed
    /// placeholder with the generic icon (keeping a closed channel's name).
    func display(_ id: String) -> LedgerImportChannel {
        if let open = enabledChannel(id) { return open }
        var removed = LedgerImportChannel.removed(id)
        if let listed = channel(id) {
            removed.label = listed.label
            removed.compactLabel = listed.compactLabel
        }
        return removed
    }

    var enabledChannels: [LedgerImportChannel] { channels.filter(\.enabled) }

    /// The channels a file can be imported with. A device-parsed channel
    /// needs a ledger on this device; a server ledger only offers LedgerCore
    /// channels.
    func importableChannels(onDevice: Bool) -> [LedgerImportChannel] {
        enabledChannels.filter { onDevice || !$0.parsesOnDevice }
    }

    /// The channels the new ledger's imports card offers, in its order.
    var setupChannels: [LedgerImportChannel] {
        enabledChannels.filter { $0.setup != nil }.sorted { ($0.setup?.order ?? 0) < ($1.setup?.order ?? 0) }
    }

    /// The imports card's ids, with `manual` (keeping the books by hand) last.
    var setupChannelIDs: [String] { setupChannels.map(\.id) + [Self.manual] }

    static let manual = "manual"

    /// The channels written when the person picks none.
    var defaultSetupChannelIDs: [String] { setupChannels.filter { $0.setup?.isDefault == true }.map(\.id) }

    func setupTitle(_ id: String) -> String {
        if id == Self.manual { return String(localized: "手动记账") }
        return channel(id)?.compactLabel ?? id
    }

    /// The open device-parsed channel whose format matches the file, if any.
    func detectOnDevice(fileName: String, data: Data) -> LedgerImportChannel? {
        let ext = "." + (fileName.split(separator: ".").last.map { String($0).lowercased() } ?? "")
        let candidates = enabledChannels.filter { channel in
            channel.csv != nil && channel.extensions.contains { $0.lowercased() == ext }
        }
        guard !candidates.isEmpty, let rows = LedgerCSVImportParser.rows(data) else { return nil }
        return candidates.first { channel in
            channel.csv.map { LedgerCSVImportParser.headerIndex(rows, format: $0) != nil } ?? false
        }
    }

    /// The channel an archived bill came from: the id LedgerCore reported,
    /// else the one its file name carries
    /// (`<start>_<end>-<channel>[-<import id>].<ext>`).
    func providerID(of document: LedgerImportDocument) -> String? {
        if let provider = document.provider, !provider.isEmpty { return provider }
        guard let name = document.name else { return nil }
        let base = name.contains(".") ? String(name[..<name.lastIndex(of: ".")!]) : name
        guard let underscore = base.firstIndex(of: "_") else { return nil }
        let after = base[base.index(after: underscore)...]
        guard after.count > 11, after[after.index(after.startIndex, offsetBy: 10)] == "-" else { return nil }
        let part = String(after.dropFirst(11))
        for id in channels.map(\.id).sorted(by: { $0.count > $1.count })
        where part == id || part.hasPrefix(id + "-") {
            return id
        }
        // A channel no longer listed: a device import names its id before
        // its `localcsv-` import id.
        if let range = part.range(of: "-" + LedgerCSVImportParser.importIDPrefix) {
            return String(part[..<range.lowerBound])
        }
        return part.isEmpty ? nil : part
    }
}

extension LedgerImportChannelRegistry {
    /// The channels shipped with the app. LedgerCore parses all of them; their
    /// bank and wallet names stay inside this data and the parsers.
    static let builtIn = LedgerImportChannelRegistry(channels: [
        LedgerImportChannel(
            id: "alipay", label: String(localized: "支付宝"), systemImage: "creditcard",
            detail: String(localized: "CSV 账单，支持基金补差选项"), extensions: [".csv"],
            capabilities: [.fundRounding],
            setup: .init(order: 10, isDefault: true, template: .init(kind: .alipay, path: "imports/alipay-config.yaml"))),
        LedgerImportChannel(
            id: "alipay-small-purse", label: String(localized: "支付宝小荷包"), compactLabel: String(localized: "小荷包"),
            systemImage: "person.2", detail: String(localized: "小荷包余额收支明细 XLSX，共同资金池消费"),
            extensions: [".xlsx"]),
        LedgerImportChannel(
            id: "wechat", label: String(localized: "微信支付"), systemImage: "message",
            detail: String(localized: "微信支付导出的明细表"), extensions: [".xlsx", ".xls"],
            setup: .init(order: 20, isDefault: true, template: .init(kind: .wechat, path: "imports/wechat-config.yaml"))),
        LedgerImportChannel(
            id: "meituan", label: String(localized: "美团"), systemImage: "takeoutbag.and.cup.and.straw",
            detail: String(localized: "美团 App 导出的交易账单明细 CSV"), extensions: [".csv"],
            setup: .init(order: 70, template: .init(kind: .meituan, path: "imports/meituan-config.yaml"))),
        LedgerImportChannel(
            id: "cmb", label: String(localized: "招商银行信用卡"), compactLabel: String(localized: "招行信用卡"),
            systemImage: "creditcard.fill", detail: String(localized: "信用卡 PDF 或已转换 CSV"), extensions: [".pdf", ".csv"],
            setup: .init(order: 40, template: .init(kind: .statement, path: "imports/cmb-credit-card-config.yaml",
                                                    title: "招商银行信用卡账单导入配置",
                                                    accountRoot: "Liabilities:CreditCard", accountMarks: ["CMB"]))),
        LedgerImportChannel(
            id: "ccb-credit", label: String(localized: "建设银行信用卡"), compactLabel: String(localized: "建行信用卡"),
            systemImage: "creditcard.fill", detail: String(localized: "信用卡邮件 EML、HTML、PDF 或标准 CSV"),
            extensions: [".eml", ".html", ".htm", ".pdf", ".csv"],
            setup: .init(order: 50, template: .init(kind: .statement, path: "imports/ccb-credit-card-config.yaml",
                                                    title: "建设银行信用卡账单导入配置",
                                                    accountRoot: "Liabilities:CreditCard", accountMarks: ["CCB"]))),
        LedgerImportChannel(
            id: "hsbchk-credit", label: String(localized: "汇丰香港信用卡"), systemImage: "creditcard.fill",
            detail: String(localized: "网上银行导出的信用卡交易 CSV"), extensions: [".csv"],
            capabilities: [.postDateBackfill],
            setup: .init(order: 60, template: .init(kind: .statement, path: "imports/hsbchk-credit-card-config.yaml",
                                                    title: "汇丰香港信用卡账单导入配置",
                                                    accountRoot: "Liabilities:CreditCard", accountMarks: ["HSBC"],
                                                    fallbackCurrency: "HKD"))),
        LedgerImportChannel(
            id: "cmb-checking", label: String(localized: "招商银行储蓄卡"), compactLabel: String(localized: "招行储蓄卡"),
            systemImage: "building.columns", detail: String(localized: "储蓄卡交易流水 CSV，PDF 可尝试"),
            extensions: [".pdf", ".csv"],
            setup: .init(order: 30, template: .init(kind: .statement, path: "imports/cmb-checking-config.yaml",
                                                    title: "招商银行储蓄卡账单导入配置",
                                                    accountRoot: "Assets:Bank", accountMarks: ["CMB"]))),
    ])
}

/// Turns a CSV bill described by a `LedgerCSVImportFormat` into an import
/// preview, on the device. Amounts stay exact decimal strings.
enum LedgerCSVImportParser {
    static let importIDPrefix = "localcsv-"

    enum ParseError: LocalizedError, Equatable {
        case unreadable
        case headerNotFound([String])
        case noRows

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "无法读取 CSV：请使用 UTF-8 编码的文本文件。")
            case let .headerNotFound(columns):
                String(localized: "没有找到表头：需要包含列 \(columns.joined(separator: "、"))。")
            case .noRows: String(localized: "账单里没有可导入的交易。")
            }
        }
    }

    /// The ledger facts a preview needs.
    struct LedgerContext: Sendable {
        /// Open account paths with their currency (may be empty).
        var accounts: [(account: String, currency: String)]
        var operatingCurrency: String
    }

    static func isDeviceImportID(_ id: String) -> Bool { id.hasPrefix(importIDPrefix) }

    static func makeImportID() -> String {
        importIDPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func preview(channel: LedgerImportChannel, fileName: String, data: Data, ledger: LedgerContext,
                        importID: String = makeImportID(), detected: Bool) throws -> LedgerImportPreview {
        guard let format = channel.csv else { throw ParseError.unreadable }
        guard let rows = rows(data) else { throw ParseError.unreadable }
        guard let headerRow = headerIndex(rows, format: format) else { throw ParseError.headerNotFound(format.header) }
        let header = rows[headerRow].map(trim)
        func column(_ name: String?) -> Int? { name.flatMap { header.firstIndex(of: $0) } }
        guard let dateColumn = column(format.date) else { throw ParseError.headerNotFound([format.date]) }
        let amountColumn = column(format.amount), outflowColumn = column(format.outflow), inflowColumn = column(format.inflow)
        guard amountColumn != nil || outflowColumn != nil || inflowColumn != nil else {
            throw ParseError.headerNotFound([format.amount ?? format.outflow ?? format.inflow ?? "amount"])
        }
        let payeeColumn = column(format.payee), narrationColumn = column(format.narration)
        let currencyColumn = column(format.currency)

        let funding = fundingAccount(format, ledger: ledger)
        let fundingCurrency = funding.flatMap { name in ledger.accounts.first { $0.account == name }?.currency }
        let expense = fallback(LedgerImportTemplates.otherExpense, root: "Expenses:", ledger: ledger)
        let income = fallback(LedgerImportTemplates.otherIncome, root: "Income:", ledger: ledger)

        var entries: [LedgerImportEntry] = []
        var skipped: [String] = []
        var raw = 0
        for (offset, row) in rows.enumerated() where offset > headerRow {
            let cells = row.map(trim)
            guard cells.contains(where: { !$0.isEmpty }) else { continue }
            raw += 1
            let line = offset + 1
            func cell(_ index: Int?) -> String { index.flatMap { $0 < cells.count ? cells[$0] : nil } ?? "" }
            guard let date = parseDate(cell(dateColumn), formats: format.dateFormats) else {
                skipped.append(String(localized: "第 \(line) 行日期无法识别，已跳过"))
                continue
            }
            let signed: Decimal?
            if let amountColumn {
                signed = parseDecimal(cell(amountColumn)).map { format.negativeIsOutflow ? $0 : -$0 }
            } else {
                let out = parseDecimal(cell(outflowColumn)) ?? 0, into = parseDecimal(cell(inflowColumn)) ?? 0
                signed = cell(outflowColumn).isEmpty && cell(inflowColumn).isEmpty ? nil : into - abs(out)
            }
            guard let signed, signed != 0 else {
                skipped.append(String(localized: "第 \(line) 行金额无法识别或为 0，已跳过"))
                continue
            }
            let rowCurrency = cell(currencyColumn).uppercased()
            let currency = !rowCurrency.isEmpty ? rowCurrency
                : (fundingCurrency.flatMap { $0.isEmpty ? nil : $0 } ?? ledger.operatingCurrency)
            let magnitude = abs(signed)
            let outflow = signed < 0
            let category = outflow ? expense : income
            let fundingAmount = text(outflow ? -magnitude : magnitude)
            let categoryAmount = text(outflow ? magnitude : -magnitude)
            let payee = cell(payeeColumn), narration = cell(narrationColumn)
            entries.append(LedgerImportEntry(
                id: "\(channel.id)-\(line)", date: date, flag: "*", payee: payee,
                narration: narration.isEmpty ? payee : narration, source: channel.id, orderID: nil, merchantID: nil,
                payTime: nil, method: nil, transactionType: nil, status: nil, type: outflow ? "支出" : "收入",
                categoryAccount: category, fundingAccount: funding ?? "",
                amount: NSDecimalNumber(decimal: magnitude).doubleValue, currency: currency, tags: nil, metadata: [:],
                postings: [
                    LedgerImportPosting(account: funding ?? "", amount: fundingAmount, currency: currency,
                                        priceKind: nil, priceAmount: nil, priceCurrency: nil),
                    LedgerImportPosting(account: category, amount: categoryAmount, currency: currency,
                                        priceKind: nil, priceAmount: nil, priceCurrency: nil),
                ]))
        }
        guard !entries.isEmpty else { throw ParseError.noRows }
        let dates = entries.map(\.date).sorted()
        var warnings = [String(localized: "\(channel.label)由本机解析：CSV 明细 \(raw) 条，生成 \(entries.count) 条。本机解析不做重复比对，请核对是否已记过。")]
        if funding == nil {
            warnings.append(String(localized: "账本里没有匹配\(channel.label)的账户：请在「批量…」里统一设置资金账户，或先新建账户。"))
        }
        warnings += skipped
        return LedgerImportPreview(
            importID: importID, provider: channel.id,
            providerDetection: LedgerImportProviderDetection(
                provider: channel.id,
                reason: detected ? String(localized: "表头与\(channel.label)的列一致") : String(localized: "手动指定渠道"),
                confidence: detected ? "high" : "medium"),
            originalFilename: fileName, dedupReport: "", entries: entries, candidateCount: entries.count,
            rawRowCount: raw, filteredRowCount: entries.count, generatedCount: entries.count,
            excludedRowCount: skipped.count, skippedDuplicateCount: 0,
            dateStart: dates.first, dateEnd: dates.last, warnings: warnings)
    }

    /// Where the original bill is archived, so the 导入 page lists it under
    /// its channel: `transactions/<year>/documents/imports/<start>_<end>-<channel>-<import id>.csv`,
    /// spelled for a root layout; `LedgerAppLayout.place` puts it in the ledger's.
    static func documentPath(preview: LedgerImportPreview) -> String? {
        guard let start = preview.dateStart, let end = preview.dateEnd, start.count >= 10,
              preview.provider.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        var ext = (preview.originalFilename.split(separator: ".").last.map { "." + $0.lowercased() }) ?? ".csv"
        if ext.count > 6 || !ext.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber }) { ext = ".csv" }
        return "transactions/\(start.prefix(4))/documents/imports/\(start)_\(end)-\(preview.provider)-\(preview.importID)\(ext)"
    }

    // MARK: - CSV

    /// The file's rows, or nil when it is not UTF-8 text. Quoted cells may
    /// hold commas, doubled quotes and line breaks.
    static func rows(_ data: Data) -> [[String]]? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var quoted = false
        var iterator = Array(text.unicodeScalars).makeIterator()
        var pending: Unicode.Scalar?
        func next() -> Unicode.Scalar? {
            if let scalar = pending { pending = nil; return scalar }
            return iterator.next()
        }
        while let scalar = next() {
            if quoted {
                if scalar == "\"" {
                    if let following = next() {
                        if following == "\"" { cell.unicodeScalars.append("\"") } else { quoted = false; pending = following }
                    } else { quoted = false }
                } else {
                    cell.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where cell.isEmpty: quoted = true
            case ",": row.append(cell); cell = ""
            case "\r":
                if let following = next(), following != "\n" { pending = following }
                row.append(cell); rows.append(row); row = []; cell = ""
            case "\n": row.append(cell); rows.append(row); row = []; cell = ""
            default: cell.unicodeScalars.append(scalar)
            }
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
        return rows
    }

    static func headerIndex(_ rows: [[String]], format: LedgerCSVImportFormat) -> Int? {
        let needed = Set(format.header + [format.date])
        return rows.prefix(50).firstIndex { row in needed.isSubset(of: Set(row.map(trim))) }
    }

    static func parseDate(_ raw: String, formats: [String]) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                formatter.dateFormat = "yyyy-MM-dd"
                return formatter.string(from: date)
            }
        }
        return nil
    }

    /// `-1,234.50`, `(12.00)`, `¥ 8.00`, `+3` → exact decimals; nil otherwise.
    static func parseDecimal(_ raw: String) -> Decimal? {
        var value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        var negative = false
        if value.hasPrefix("(") && value.hasSuffix(")") {
            negative = true
            value = String(value.dropFirst().dropLast())
        }
        value = String(value.filter { $0.isNumber || $0 == "." || $0 == "-" || $0 == "+" })
        if value.hasPrefix("-") { negative.toggle(); value.removeFirst() } else if value.hasPrefix("+") { value.removeFirst() }
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              value.filter({ $0 == "." }).count <= 1,
              let number = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return negative ? -number : number
    }

    private static func text(_ value: Decimal) -> String {
        var value = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSDecimalNumber(decimal: rounded)) ?? "\(rounded)"
    }

    private static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fundingAccount(_ format: LedgerCSVImportFormat, ledger: LedgerContext) -> String? {
        guard let root = format.accountRoot, !root.isEmpty else { return nil }
        let candidates = ledger.accounts.map(\.account).filter { $0 == root || $0.hasPrefix(root + ":") }
        for mark in format.accountMarks {
            if let hit = candidates.first(where: { $0.localizedCaseInsensitiveContains(mark) }) { return hit }
        }
        return format.accountMarks.isEmpty ? candidates.first : nil
    }

    /// The preferred catch-all when the ledger opens it, else the ledger's
    /// first account under the root, else the catch-all (the review flags it).
    private static func fallback(_ preferred: String, root: String, ledger: LedgerContext) -> String {
        let accounts = ledger.accounts.map(\.account)
        if accounts.contains(preferred) { return preferred }
        return accounts.first { $0.hasPrefix(root) } ?? preferred
    }
}
