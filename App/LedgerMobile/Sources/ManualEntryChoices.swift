import Foundation

extension ManualEntryHistory {
    /// The most used of `accounts`, with a choice made elsewhere (全部, a
    /// merchant) in the last place.
    func shown(_ accounts: [LedgerAccount], selected: LedgerAccount?, limit: Int) -> [LedgerAccount] {
        var shown = Array(ranked(accounts).prefix(limit))
        if let selected, !shown.contains(where: { $0.account == selected.account }) {
            if shown.count == limit { shown.removeLast() }
            shown.append(selected)
        }
        return shown
    }
}
