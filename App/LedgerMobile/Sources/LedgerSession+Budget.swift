import Foundation

/// 预算 on the open local ledger.
extension LedgerSession {
    var canEditBudgets: Bool { isLocal && phase == .ready && !isReadOnlyLedger }

    func budget(month: String) async throws -> LedgerBudgetOverview {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("budgets")
        }
        let overview = try await localRepository.budgetOverview(month: month, today: LedgerDateRange.today(now: now),
                                                                currency: ledger?.valuationCurrency ?? "CNY")
        guard phase == .ready, !privacyShielded, self.localRepository === localRepository else { throw CancellationError() }
        return overview
    }

    /// One validated change, then the new revision on every page.
    func saveBudgets(_ changes: [LedgerBudgetChange], month: String, scope: LedgerBudgetScope, sources: [String]) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        try await localRepository.saveBudgets(changes, month: month, scope: scope, sources: sources)
        guard epoch == sessionEpoch else { throw CancellationError() }
        await refresh()
    }

    /// The month's newest transactions in a budget's categories.
    func budgetTransactions(account: String, month: String, limit: Int = 5) async throws -> [LedgerTransaction] {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("budgets")
        }
        return try await localRepository.budgetTransactions(account: account, start: LedgerBudgetMonth.first(month),
                                                            end: LedgerBudgetMonth.last(month), limit: limit)
    }
}
