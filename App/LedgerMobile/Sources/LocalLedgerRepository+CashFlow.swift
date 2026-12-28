import Foundation

/// 现金流: expected by the engine, planned entries written to `cash-flow.bean`.
extension LocalLedgerRepository {
    /// `accounts` are the ones that count; none leaves it to the engine.
    func cashFlow(today: String, currency: String, accounts: [String]) async throws -> LedgerCashFlowReport {
        var query = ["date": today, "valuationCurrency": currency]
        if !accounts.isEmpty { query["accounts"] = accounts.joined(separator: " ") }
        return try await readSnapshot("/api/ledger/cash-flow", query: query).1.decode(LedgerCashFlowReport.self)
    }

    func editCashFlow(_ change: @escaping @Sendable (inout LedgerCashFlowFile) throws -> Void) async throws {
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            try Self.changeAppFile(LedgerCashFlowFile.path, in: root, entrypoint: entrypoint) { text in
                var file = LedgerCashFlowFile(text: text)
                try change(&file)
                return file.text
            }
        }
    }
}
