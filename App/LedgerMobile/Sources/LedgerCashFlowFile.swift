import Foundation

// 加一笔预计: one Beancount `custom` directive each in `cash-flow.bean`, which
// other tools skip:
//
//     2027-01-28 custom "cash-flow" "3f2a9c1e" "车险" -2600.00 CNY
//       added: 2026-12-28
//       every: "1 year"
//
// It is no entry: nothing is booked, and it is done once the ledger has a
// matching one. The engine reads it (`local_cash_flow.go`); keep the two
// together.

struct LedgerCashFlowDraft: Equatable, Sendable {
    var id = LedgerRecurringRule.newID()
    var name = ""
    /// Always positive.
    var amount = 0
    var currency = "CNY"
    var isIncome = false
    var date = ""
    var yearly = false
    var added = ""

    var signed: Int { isIncome ? amount : -amount }
    /// The name on one line.
    var cleanedName: String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var isComplete: Bool { !cleanedName.isEmpty && amount > 0 && LedgerRecurringSchedule.date(date) != nil }

    /// As one of the forecast's sums.
    var item: LedgerCashFlowItem { .init(date: date, name: cleanedName, amount: signed, source: .planned, key: id) }
}

extension LedgerCashFlowDraft {
    init(_ planned: LedgerCashFlowPlanned) {
        self.init(id: planned.id, name: planned.name, amount: abs(planned.amount), currency: planned.currency,
                  isIncome: planned.amount > 0, date: planned.date, yearly: planned.yearly, added: planned.added)
    }
}

struct LedgerCashFlowFile: Equatable, Sendable {
    static let path = "cash-flow.bean"

    enum Failure: LocalizedError, Equatable {
        /// Written by hand in another file, or gone since the page was read.
        case missing

        var errorDescription: String? { String(localized: "cash-flow.bean 里找不到这一笔，可能已经改过了。") }
    }

    private(set) var lines: [String]

    init(text: String = "") {
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n" }

    /// Adds one, or replaces the one with the same id where it stands.
    mutating func save(_ draft: LedgerCashFlowDraft, replacing: Bool) throws {
        var written = ["\(draft.date) custom \"cash-flow\" \(LedgerRecurringFile.quoted(draft.id)) \(LedgerRecurringFile.quoted(draft.cleanedName)) \(LedgerBudgetInput.number(minorUnits: draft.signed)) \(draft.currency)"]
        if !draft.added.isEmpty { written.append("  added: \(draft.added)") }
        if draft.yearly { written.append("  every: \"1 year\"") }
        guard replacing else {
            lines += written
            return
        }
        guard let range = range(of: draft.id) else { throw Failure.missing }
        // What someone wrote under it by hand stays.
        let kept = lines[range].dropFirst().filter { line in
            let line = line.drop(while: \.isWhitespace)
            return !line.hasPrefix("added:") && !line.hasPrefix("every:")
        }
        lines.replaceSubrange(range, with: written + kept)
    }

    mutating func remove(id: String) throws {
        guard let range = range(of: id) else { throw Failure.missing }
        lines.removeSubrange(range)
    }

    private func range(of id: String) -> Range<Int>? {
        let header = #/^\d{4}-\d{2}-\d{2}\s+custom\s+"cash-flow"(.*)$/#
        guard let start = lines.firstIndex(where: { line in
            guard let match = line.wholeMatch(of: header) else { return false }
            var rest = match.1
            return LedgerRecurringFile.string(&rest) == id
        }) else { return nil }
        var end = start + 1
        while end < lines.count, lines[end].first?.isWhitespace == true, !lines[end].allSatisfy(\.isWhitespace) { end += 1 }
        return start..<end
    }
}
