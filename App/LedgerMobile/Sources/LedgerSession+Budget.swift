import Foundation

/// 预算 on the open local ledger.
extension LedgerSession {
    var canEditBudgets: Bool { isLocal && phase == .ready && !isReadOnlyLedger }

    /// The open ledger when it is one on this device.
    var localLedgerID: UUID? {
        guard case let .local(id) = location else { return nil }
        return id
    }

    /// The budgets of a day, today unless another is given.
    func budget(on day: String? = nil) async throws -> LedgerBudgetOverview {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("budgets")
        }
        let today = LedgerDateRange.today(now: now)
        let overview = try await localRepository.budgetOverview(day: day ?? today, today: today, currency: ledger?.valuationCurrency ?? "CNY")
        guard phase == .ready, !privacyShielded, self.localRepository === localRepository else { throw CancellationError() }
        return overview
    }

    /// One validated change, then the new revision on every page.
    func saveBudgets(_ changes: [LedgerBudgetChange], sources: [String]) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        try await localRepository.saveBudgets(changes, today: LedgerDateRange.today(now: now), sources: sources)
        guard epoch == sessionEpoch else { throw CancellationError() }
        // The one put first stays first under its new name.
        for case let .save(draft, replacing?) in changes where pinnedBudget == replacing { pinnedBudget = draft.key }
        await refresh()
    }

    /// The newest entries that count toward a budget.
    func budgetTransactions(_ line: LedgerBudgetLine, limit: Int) async throws -> [LedgerTransaction] {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("budgets")
        }
        return try await localRepository.budgetTransactions(line, limit: limit)
    }

    /// The budget put first; nil leaves it to the app.
    var pinnedBudget: String? {
        get { localLedgerID.flatMap { LedgerBudgetPreference.pinned($0) } }
        set {
            guard let id = localLedgerID else { return }
            objectWillChange.send()
            LedgerBudgetPreference.pin(newValue, id)
        }
    }

    var declinedBudgetTidy: Bool { localLedgerID.map { LedgerBudgetPreference.declinedTidy($0) } ?? true }

    func declineBudgetTidy() {
        guard let id = localLedgerID else { return }
        objectWillChange.send()
        LedgerBudgetPreference.declineTidy(id)
    }
}
