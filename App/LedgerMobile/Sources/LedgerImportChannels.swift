import Foundation

/// One bill import channel, as data. `LedgerImportChannelRegistry` is the
/// app's only list of channels: the 导入 page, the import picker, the new
/// ledger's imports card, the widgets and the configuration files a new
/// ledger starts with all read it. Adding or closing a channel changes that
/// data, never a view.
///
/// LedgerCore parses every channel, so an id must be one it knows. A bank
/// with no channel of its own goes through `table`, whose columns the person
/// confirms once (`ImportTableColumnsView`).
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
    /// Any table with a date and an amount.
    static let tableID = "table"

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

    init(id: String, label: String, compactLabel: String? = nil, systemImage: String = LedgerImportChannel.genericImage,
         detail: String = "", extensions: [String] = [".csv"], enabled: Bool = true,
         capabilities: Set<Capability> = [], setup: Setup? = nil) {
        self.id = id
        self.label = label
        self.compactLabel = compactLabel ?? label
        self.systemImage = systemImage
        self.detail = detail
        self.extensions = extensions
        self.enabled = enabled
        self.capabilities = capabilities
        self.setup = setup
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
    }

    func has(_ capability: Capability) -> Bool { capabilities.contains(capability) }

    /// The picker's description of the channel.
    var info: LedgerImportProviderInfo {
        LedgerImportProviderInfo(id: id, label: label, detail: detail, extensions: extensions,
                                 accept: extensions.joined(separator: ","), engine: nil)
    }

    /// A channel the registry does not list (or lists as closed): shown with
    /// the generic icon and its raw id, never dropped.
    static func removed(_ id: String) -> LedgerImportChannel {
        LedgerImportChannel(id: id, label: id.isEmpty ? String(localized: "其他渠道") : id, enabled: false)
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
        // Older versions parsed some bills on the device and named the
        // channel before a `localcsv-` import id.
        if let range = part.range(of: "-localcsv-") {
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
            detail: String(localized: "微信支付导出的明细表"), extensions: [".xlsx", ".xls", ".csv"],
            setup: .init(order: 20, isDefault: true, template: .init(kind: .wechat, path: "imports/wechat-config.yaml"))),
        LedgerImportChannel(
            id: "meituan", label: String(localized: "美团"), systemImage: "takeoutbag.and.cup.and.straw",
            detail: String(localized: "美团 App 导出的交易账单明细 CSV"), extensions: [".csv"],
            setup: .init(order: 70, template: .init(kind: .meituan, path: "imports/meituan-config.yaml"))),
        LedgerImportChannel(
            id: "jd", label: String(localized: "京东"), systemImage: "bag",
            detail: String(localized: "京东 App 导出的交易流水 CSV"), extensions: [".csv"]),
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
        LedgerImportChannel(
            id: LedgerImportChannel.tableID, label: String(localized: "其他银行表格"), compactLabel: String(localized: "其他银行"),
            systemImage: "tablecells", detail: String(localized: "其他银行或信用卡的 CSV、Excel 明细，或账单邮件"),
            extensions: [".csv", ".tsv", ".txt", ".xlsx", ".xls", ".html", ".htm", ".eml"]),
        LedgerImportChannel(
            id: "bank-file", label: String(localized: "银行标准格式"), compactLabel: String(localized: "标准格式"),
            systemImage: "building.columns", detail: String(localized: "各国银行导出的 OFX、QFX、QIF、CAMT.053 或 MT940"),
            extensions: [".ofx", ".qfx", ".qbo", ".qif", ".xml", ".sta", ".mt940", ".940", ".txt"]),
        LedgerImportChannel(
            id: "pdf", label: String(localized: "PDF 账单"), systemImage: "doc.richtext",
            detail: String(localized: "其他银行的文字版 PDF，读出后逐笔核对"), extensions: [".pdf"]),
    ])
}
