import Foundation

/// 账本体检 on the open local ledger.
extension LedgerSession {
    func checkLedger() async throws -> LedgerCheckReport {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("check")
        }
        let report = try await localRepository.checkResponse(["today": LedgerDateRange.today(now: now)]).decode(LedgerCheckReport.self)
        guard phase == .ready, !privacyShielded, self.localRepository === localRepository else { throw CancellationError() }
        return report
    }
}
