import Foundation

/// Which column of a bank's table is which, by index into its header. The
/// person confirms it once for a table LedgerCore does not know; it is kept in
/// the ledger with the import, so the next bill is read without asking.
struct LedgerImportTableColumns: Codable, Equatable, Sendable {
    /// How money out is told apart in a single amount column.
    enum Sign: String, Codable, CaseIterable, Identifiable, Sendable {
        case negativeOut, positiveOut
        /// All amounts are positive; the description says which way they went.
        case words
        var id: Self { self }
    }

    enum DateOrder: String, Codable, CaseIterable, Identifiable, Sendable {
        case dmy, mdy
        var id: Self { self }
    }

    /// The payment method the bill's entries carry, such as the bank's name.
    var name: String?
    var date: Int?
    var postDate: Int?
    /// One column of amounts, or `outflow` and `inflow` instead.
    var amount: Int?
    var outflow: Int?
    var inflow: Int?
    var direction: Int?
    var payee: Int?
    var description: Int?
    var currency: Int?
    var balance: Int?
    var card: Int?
    var sign: Sign?
    var dateOrder: DateOrder?
    var defaultCurrency: String?
    var creditCard: Bool?

    static let unavailable = LedgerAPIError.incompatibleServer(String(localized: "只有本机账本可以导入没见过的表格"))

    var usesTwoAmounts: Bool { amount == nil && (outflow != nil || inflow != nil) }

    /// Carries the chosen column over between the one-amount and two-amount
    /// layouts, so switching over and back keeps it.
    mutating func useTwoAmounts(_ two: Bool) {
        if two {
            outflow = amount
            amount = nil
            direction = nil
        } else {
            amount = outflow ?? inflow
            outflow = nil
            inflow = nil
        }
    }
}

/// LedgerCore's answer to a table: the columns, and how the rows read with them.
struct LedgerImportTableChoice: Decodable, Equatable, Sendable {
    struct Row: Decodable, Equatable, Sendable {
        let date: String
        let amount: String
        let currency: String
        let payee: String
        let description: String

        var isOutflow: Bool { amount.hasPrefix("-") }
        var title: String { payee.isEmpty ? description : payee }
        var detail: String { description == title ? date : date + " · " + description }
    }

    /// The table's running balance, added up against its amounts.
    struct Balance: Decodable, Equatable, Sendable {
        let checked: Int
        let matched: Int
        var holds: Bool { checked > 0 && matched == checked }
    }

    /// The files that can be a table to sort out.
    static let fileExtensions: Set<String> = [".csv", ".tsv", ".txt", ".xlsx", ".xls", ".html", ".htm", ".eml"]

    let header: [String]
    let rows: [[String]]
    let columns: LedgerImportTableColumns
    let sample: [Row]
    let rowCount: Int
    let unreadCount: Int
    let balance: Balance
    let problem: String?
    let recognized: Bool

    /// A column's first cell that says something, to tell columns apart.
    func example(_ column: Int) -> String {
        for row in rows where row.indices.contains(column) {
            let cell = row[column].trimmingCharacters(in: .whitespacesAndNewlines)
            if !cell.isEmpty { return cell }
        }
        return ""
    }
}
