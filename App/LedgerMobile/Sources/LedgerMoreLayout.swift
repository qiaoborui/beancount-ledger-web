import Foundation

/// An entry of the 更多 page. 设置 is not one: it stays at the top.
enum LedgerMoreEntry: String, CaseIterable, Identifiable, Sendable {
    case overview, transactions, accounts
    case incomeExpense, investments, reports
    case search, categories, imports, currencies, query
    case linuxTerminal, linuxFiles

    var id: String { rawValue }

    enum Group: CaseIterable, Sendable {
        case ledger, analysis, tools, linux
    }

    var group: Group {
        switch self {
        case .overview, .transactions, .accounts: .ledger
        case .incomeExpense, .investments, .reports: .analysis
        case .search, .categories, .imports, .currencies, .query: .tools
        case .linuxTerminal, .linuxFiles: .linux
        }
    }
}

/// How the person arranged the 更多 page: the entries pinned to 常用, in
/// their order, and the entries hidden from it. Kept in UserDefaults as one
/// string; values a later version drops are skipped when read.
struct LedgerMoreLayout: Equatable, Sendable {
    private(set) var pinned: [LedgerMoreEntry]
    private(set) var hidden: [LedgerMoreEntry]

    static let storageKey = "ledger.more.layout"
    static let standard = LedgerMoreLayout(pinned: [.incomeExpense, .investments, .imports, .search], hidden: [])

    init(pinned: [LedgerMoreEntry], hidden: [LedgerMoreEntry]) {
        var seen = Set<LedgerMoreEntry>()
        self.pinned = pinned.filter { seen.insert($0).inserted }
        self.hidden = hidden.filter { seen.insert($0).inserted }
    }

    /// `pinned` and `hidden` as `a,b|c`; empty or unreadable is the standard layout.
    init(storage: String) {
        let parts = storage.split(separator: "|", omittingEmptySubsequences: false)
        guard !storage.isEmpty, parts.count == 2 else { self = .standard; return }
        func entries(_ part: Substring) -> [LedgerMoreEntry] {
            part.split(separator: ",").compactMap { LedgerMoreEntry(rawValue: String($0)) }
        }
        self.init(pinned: entries(parts[0]), hidden: entries(parts[1]))
    }

    var storage: String {
        pinned.map(\.rawValue).joined(separator: ",") + "|" + hidden.map(\.rawValue).joined(separator: ",")
    }

    func isPinned(_ entry: LedgerMoreEntry) -> Bool { pinned.contains(entry) }
    func isHidden(_ entry: LedgerMoreEntry) -> Bool { hidden.contains(entry) }

    /// 常用 as shown: the pinned entries this device and session offer.
    func pinnedEntries(available: Set<LedgerMoreEntry>) -> [LedgerMoreEntry] {
        pinned.filter(available.contains)
    }

    /// A group's rows below 常用. Editing lists the hidden ones too.
    func listed(_ group: LedgerMoreEntry.Group, available: Set<LedgerMoreEntry>, includingHidden: Bool) -> [LedgerMoreEntry] {
        LedgerMoreEntry.allCases.filter {
            $0.group == group && available.contains($0) && !isPinned($0) && (includingHidden || !isHidden($0))
        }
    }

    /// Pinning shows an entry again.
    mutating func pin(_ entry: LedgerMoreEntry) {
        hidden.removeAll { $0 == entry }
        if !pinned.contains(entry) { pinned.append(entry) }
    }

    mutating func unpin(_ entry: LedgerMoreEntry) {
        pinned.removeAll { $0 == entry }
    }

    /// Hiding takes an entry out of 常用 too.
    mutating func toggleHidden(_ entry: LedgerMoreEntry) {
        if let index = hidden.firstIndex(of: entry) {
            hidden.remove(at: index)
        } else {
            pinned.removeAll { $0 == entry }
            hidden.append(entry)
        }
    }

    /// Moves a pinned entry to `target`'s place, as a drag over it does.
    mutating func move(_ entry: LedgerMoreEntry, to target: LedgerMoreEntry) {
        guard entry != target, let from = pinned.firstIndex(of: entry), let to = pinned.firstIndex(of: target) else { return }
        pinned.remove(at: from)
        pinned.insert(entry, at: to)
    }

    /// Moves a pinned entry one place earlier (`-1`) or later (`1`).
    mutating func shift(_ entry: LedgerMoreEntry, by offset: Int) {
        guard let from = pinned.firstIndex(of: entry) else { return }
        let to = from + offset
        guard pinned.indices.contains(to) else { return }
        pinned.swapAt(from, to)
    }
}
