import Foundation

extension LedgerDestination {
    /// The rows of the regular-width sidebar, group by group, top to bottom
    /// (`LedgerSidebar`). The keyboard's ⌘1…⌘9 follow the same order.
    static let sidebarSections: [[LedgerDestination]] = [
        [.overview, .transactions, .accounts],
        [.incomeExpense, .investments],
        [.search, .imports, .query, .agent],
        [.settings],
    ]
}

/// What the keyboard commands (the menu bar on a Mac, the ⌘ list on an iPad)
/// and the ⌘K command palette may do right now. Built from the session by
/// the shell; kept small and `Equatable` so the menu bar is only built again
/// when one of these changes.
struct LedgerCommandContext: Equatable, Sendable {
    /// A ledger is open and unlocked, and the shell takes input.
    var ready = false
    /// The ledger is on this device (记一笔, Pilot and imports write locally).
    var isLocal = false
    /// 同步 has something to do: a local ledger with Git or a folder and no
    /// sync running, or a remote ledger to refresh.
    var canSync = false
    /// A split view is on screen, so 显示/隐藏边栏 acts.
    var sidebarAvailable = false
}

/// What a keyboard command or a palette row does.
enum LedgerCommandAction: Hashable, Sendable {
    case page(LedgerDestination)
    case record
    case importBills
    case sync
    case newConversation
    case toggleSidebar
    /// The whole-ledger search page with this query.
    case search(String)
    /// An account's page.
    case account(String, currency: String)
}

/// The keyboard shortcuts, in one place for the menu bar, the palette's
/// hints and the tests.
enum LedgerKeyboardShortcuts {
    /// ⌘1…⌘9: the sidebar's pages in order; 设置 is ⌘, instead.
    static var numberedPages: [LedgerDestination] {
        Array(LedgerDestination.sidebarSections.joined().filter { $0 != .settings }.prefix(9))
    }

    /// The shortcut shown beside an action in the palette, Mac style.
    static func hint(for action: LedgerCommandAction) -> String? {
        switch action {
        case let .page(destination):
            if destination == .settings { return "⌘," }
            guard let index = numberedPages.firstIndex(of: destination) else { return nil }
            return "⌘\(index + 1)"
        case .record: return "⌘N"
        case .importBills: return "⇧⌘I"
        case .sync: return "⌘R"
        case .newConversation: return "⇧⌘N"
        case .toggleSidebar: return "⌃⌘S"
        case .search, .account: return nil
        }
    }
}

/// A title's pinyin: its syllables, run together, and their initials
/// (交易账本: jiao yi zhang ben, jiaoyizhangben, jyzb).
struct LedgerPinyin: Hashable, Sendable {
    let words: [String]
    let joined: String
    let initials: String
}

/// One row of the command palette.
struct LedgerCommandPaletteItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    var subtitle: String?
    let symbol: String
    /// Other words it answers to (English names, synonyms).
    var keywords: [String]
    let action: LedgerCommandAction
    /// Worked out once, as the palette opens, rather than on each keystroke.
    let pinyin: LedgerPinyin?

    init(id: String, title: String, subtitle: String? = nil, symbol: String, keywords: [String] = [],
         action: LedgerCommandAction) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.keywords = keywords
        self.action = action
        pinyin = LedgerCommandPaletteCatalog.pinyin(title)
    }

    var shortcut: String? { LedgerKeyboardShortcuts.hint(for: action) }
}

/// The palette's rows and how a query picks and orders them. Pure, so the
/// ranking is tested without a window.
enum LedgerCommandPaletteCatalog {
    /// Account rows shown for one query, at most.
    static let accountLimit = 6

    /// The pages and actions available in `context`, in the order shown for
    /// an empty query: actions first, then the pages in sidebar order.
    static func commands(context: LedgerCommandContext) -> [LedgerCommandPaletteItem] {
        var items: [LedgerCommandPaletteItem] = []
        if context.isLocal {
            items.append(.init(id: "action.record", title: String(localized: "记一笔"), symbol: "plus",
                               keywords: ["new transaction", "add", "record", "entry"], action: .record))
            items.append(.init(id: "action.newConversation", title: String(localized: "新对话"),
                               subtitle: String(localized: "Pilot"), symbol: "square.and.pencil",
                               keywords: ["new chat", "assistant", "agent", "ai", "助手"], action: .newConversation))
        }
        items.append(.init(id: "action.import", title: String(localized: "导入账单"), symbol: "tray.and.arrow.down",
                           keywords: ["import", "bill", "statement", "csv"], action: .importBills))
        if context.canSync {
            items.append(.init(id: "action.sync", title: context.isLocal ? String(localized: "同步账本") : String(localized: "刷新账本"),
                               symbol: "arrow.triangle.2.circlepath", keywords: ["sync", "refresh", "git", "pull", "push"],
                               action: .sync))
        }
        if context.sidebarAvailable {
            items.append(.init(id: "action.sidebar", title: String(localized: "显示或隐藏边栏"), symbol: "sidebar.left",
                               keywords: ["sidebar", "toggle"], action: .toggleSidebar))
        }
        for destination in LedgerDestination.sidebarSections.joined() {
            // Pilot runs on a local ledger only.
            if destination == .agent, !context.isLocal { continue }
            items.append(.init(id: "page." + destination.rawValue, title: destination.title,
                               subtitle: String(localized: "页面"), symbol: destination.systemImage,
                               keywords: pageKeywords(destination), action: .page(destination)))
        }
        return items
    }

    private static func pageKeywords(_ destination: LedgerDestination) -> [String] {
        var words = [destination.compactTitle]
        switch destination {
        case .overview: words += ["overview", "home", "dashboard"]
        case .incomeExpense: words += ["income", "expense", "analysis"]
        case .investments: words += ["investments", "portfolio"]
        case .query: words += ["query", "bql", "sql"]
        case .agent: words += ["assistant", "agent", "ai", "chat", "助手", "账本助手"]
        case .imports: words += ["import", "bills"]
        case .transactions: words += ["transactions", "journal", "ledger", "流水"]
        case .accounts: words += ["accounts", "balance"]
        case .settings: words += ["settings", "preferences", "Face ID", "privacy", "更多"]
        case .search: words += ["search", "find"]
        }
        return words
    }

    /// The rows for `query`: every command for an empty query; otherwise the
    /// matching commands and accounts, best first, and last a row that
    /// searches the whole ledger (transactions included) for the query.
    static func results(query: String, commands: [LedgerCommandPaletteItem],
                        accounts: [LedgerCommandPaletteItem]) -> [LedgerCommandPaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return commands }
        var scored: [(item: LedgerCommandPaletteItem, score: Int, order: Int)] = []
        for (order, item) in commands.enumerated() {
            if let score = score(item, query: trimmed) { scored.append((item, score, order)) }
        }
        var accountRows: [(item: LedgerCommandPaletteItem, score: Int, order: Int)] = []
        for (order, item) in accounts.enumerated() {
            // An account ranks below a command that matches as well.
            if let score = score(item, query: trimmed) { accountRows.append((item, score - 1, commands.count + order)) }
        }
        accountRows.sort { $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score }
        scored += accountRows.prefix(accountLimit)
        scored.sort { $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score }
        let search = LedgerCommandPaletteItem(
            id: "search", title: String(localized: "在账本中搜索“\(trimmed)”"),
            subtitle: String(localized: "交易、账户、标签和文件"), symbol: "magnifyingglass", action: .search(trimmed))
        return scored.map(\.item) + [search]
    }

    /// The palette's rows for the ledger's open accounts.
    static func accountItems(_ accounts: [LedgerAccount]) -> [LedgerCommandPaletteItem] {
        accounts.filter { $0.active && !$0.isHidden }.map(accountItem)
    }

    static func accountItem(_ account: LedgerAccount) -> LedgerCommandPaletteItem {
        let label = account.label.isEmpty ? account.account : account.label
        return LedgerCommandPaletteItem(
            id: "account." + account.account + "." + account.currency, title: label,
            subtitle: account.account, symbol: "book.closed",
            keywords: [account.alias, account.account, account.currency].compactMap { $0 },
            action: .account(account.account, currency: account.currency))
    }

    /// How well `item` answers `query`, higher is better; nil when it does
    /// not. The title counts more than the other words; Chinese titles also
    /// answer to their pinyin and its initials (交易账本: jiaoyi, jyzb).
    static func score(_ item: LedgerCommandPaletteItem, query: String) -> Int? {
        let query = fold(query)
        guard !query.isEmpty else { return 0 }
        var best: Int?
        func consider(_ value: Int?) {
            guard let value else { return }
            best = max(best ?? value, value)
        }
        let title = fold(item.title)
        consider(match(title, query: query))
        for keyword in item.keywords + [item.subtitle].compactMap({ $0 }) {
            consider(match(fold(keyword), query: query).map { $0 - 150 })
        }
        if let pinyin = item.pinyin {
            if pinyin.initials.hasPrefix(query) { consider(query.count > 1 ? 650 : 300) }
            if pinyin.joined.hasPrefix(query) { consider(620) } else if pinyin.joined.contains(query) { consider(380) }
            if pinyin.words.contains(where: { $0.hasPrefix(query) }) { consider(560) }
        }
        if best == nil, isSubsequence(query, of: title) { consider(100) }
        return best
    }

    private static func match(_ text: String, query: String) -> Int? {
        if text == query { return 1000 }
        if text.hasPrefix(query) { return 800 }
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":/-_·"))
        if text.components(separatedBy: separators).contains(where: { $0.hasPrefix(query) }) { return 600 }
        if text.contains(query) { return 400 }
        let words = query.split(whereSeparator: \.isWhitespace)
        if words.count > 1, words.allSatisfy({ text.contains($0) }) { return 300 }
        return nil
    }

    private static func isSubsequence(_ query: String, of text: String) -> Bool {
        guard query.count > 1 else { return false }
        var remaining = Substring(query)
        for character in text where character == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return true }
        }
        return false
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pinyin of a title with Chinese in it: its syllables, the
    /// syllables run together and their initials; nil for a title without.
    static func pinyin(_ text: String) -> LedgerPinyin? {
        guard text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return nil }
        #if canImport(Darwin)
        guard let latin = text.applyingTransform(.mandarinToLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) else { return nil }
        let words = fold(latin).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return nil }
        return LedgerPinyin(words: words, joined: words.joined(), initials: String(words.compactMap(\.first)))
        #else
        return nil
        #endif
    }
}
