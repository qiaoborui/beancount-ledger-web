import Foundation

/// 事件 on the open ledger. The names and dates are read and written on a
/// local ledger only; the list and the reports also work without them.
extension LedgerSession {
    var canEditEvents: Bool { isLocal && phase == .ready && !isReadOnlyLedger }

    func events() async throws -> LedgerEventsSnapshot {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("events")
        }
        let snapshot = try await localRepository.events()
        guard phase == .ready, !privacyShielded, self.localRepository === localRepository else { throw CancellationError() }
        keepLocalEvents(snapshot)
        return snapshot
    }

    /// Names or dates a tag in one validated change, then presents the new revision.
    func saveEvent(_ record: LedgerEventRecord, isNew: Bool = false) async throws {
        try await changeEvents { try await $0.saveEvent(record, isNew: isNew) }
    }

    func removeEvent(tag: String) async throws {
        try await changeEvents { try await $0.removeEvent(tag: tag) }
    }

    private func changeEvents(_ change: (LocalLedgerRepository) async throws -> Void) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        try await change(localRepository)
        guard epoch == sessionEpoch else { throw CancellationError() }
        await refresh()
    }
}
