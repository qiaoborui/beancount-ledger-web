import Foundation

/// 现金流 on the open local ledger.
extension LedgerSession {
    var canEditCashFlow: Bool { isLocal && phase == .ready && !isReadOnlyLedger }

    func cashFlow() async throws -> LedgerCashFlowReport {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("cash flow")
        }
        let report = try await localRepository.cashFlow(today: LedgerDateRange.today(now: now),
            currency: ledger?.valuationCurrency ?? "CNY", accounts: cashFlowSettings.accounts)
        guard phase == .ready, !privacyShielded, self.localRepository === localRepository else { throw CancellationError() }
        return report
    }

    /// One validated change, then the new revision on every page.
    func saveCashFlow(_ draft: LedgerCashFlowDraft, replacing: Bool) async throws {
        try await editCashFlow { try $0.save(draft, replacing: replacing) }
    }

    func removeCashFlow(id: String) async throws {
        try await editCashFlow { try $0.remove(id: id) }
    }

    private func editCashFlow(_ change: @escaping @Sendable (inout LedgerCashFlowFile) throws -> Void) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        try await localRepository.editCashFlow(change)
        guard epoch == sessionEpoch else { throw CancellationError() }
        await refresh()
    }

    var cashFlowSettings: LedgerCashFlowSettings {
        get { localLedgerID.map { LedgerCashFlowSettings.load($0) } ?? LedgerCashFlowSettings() }
        set {
            guard let id = localLedgerID, newValue != cashFlowSettings else { return }
            objectWillChange.send()
            newValue.save(id)
        }
    }
}
