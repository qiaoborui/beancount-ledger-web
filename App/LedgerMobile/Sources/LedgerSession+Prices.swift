import Foundation

/// 汇率与价格 on the open local ledger.
extension LedgerSession {
    private static var exchangeRateUpdateRunning = false
    private static var exchangeRateRetryAfter = Date.distantPast

    var canEditPrices: Bool { isLocal && phase == .ready && !isReadOnlyLedger }

    /// The currency rates are kept in, and the ledger's foreign currencies.
    func exchangeRateCurrencies() async throws -> (target: String, currencies: [String]) {
        guard phase == .ready, let localRepository, let ledger else {
            throw LedgerRepositoryError.capabilityUnavailable("prices")
        }
        let target = try await localRepository.operatingCurrency() ?? ledger.valuationCurrency
        return (target, LedgerExchangeRateSettings.currencies(in: ledger.commodities, target: target))
    }

    /// Fetches today's rates and writes the new ones. Returns how many were
    /// written. What was fetched is kept even when some currencies failed,
    /// which is then thrown.
    @discardableResult
    func updateExchangeRates(client: LedgerExchangeRateClient = .init()) async throws -> Int {
        guard canEditPrices, !Self.exchangeRateUpdateRunning, let localRepository, let id = currentLocalLedgerDescriptor?.id else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        Self.exchangeRateUpdateRunning = true
        defer { Self.exchangeRateUpdateRunning = false }
        let epoch = sessionEpoch
        let (target, available) = try await exchangeRateCurrencies()
        let excluded = LedgerExchangeRateSettings.load(id).excluded
        let (entries, failed) = try await client.rates(available.filter { !excluded.contains($0) }, in: target)
        // The ledger may have been locked or switched while the rates loaded.
        guard epoch == sessionEpoch, canEditPrices, self.localRepository === localRepository else { throw CancellationError() }
        let written = try await localRepository.savePrices(entries)
        guard epoch == sessionEpoch else { throw CancellationError() }
        if written > 0 { await refresh() }
        guard failed.isEmpty else { throw LedgerExchangeRateError.unavailable(failed) }
        var settings = LedgerExchangeRateSettings.load(id)
        settings.updatedOn = Self.exchangeRateDay()
        settings.save(id)
        return written
    }

    /// Once a day, when the user turned it on. Quiet on failure: the rates in
    /// the ledger keep their dates, and a later return to the app tries again.
    func updateExchangeRatesIfDue() async {
        guard canEditPrices, !isDemoMode, !isStorageSyncBusy, !isLocalOperationBusy, Date() >= Self.exchangeRateRetryAfter,
              let id = currentLocalLedgerDescriptor?.id else { return }
        let settings = LedgerExchangeRateSettings.load(id)
        guard settings.automatic, settings.updatedOn != Self.exchangeRateDay() else { return }
        do { try await updateExchangeRates() } catch {
            Self.exchangeRateRetryAfter = Date().addingTimeInterval(30 * 60)
        }
    }

    /// Records one price by hand, or corrects the one recorded for that day.
    func savePrice(_ entry: LedgerPriceEntry) async throws {
        guard canEditPrices, let localRepository else { throw LedgerRepositoryError.capabilityUnavailable("local writes") }
        let epoch = sessionEpoch
        try await localRepository.savePrices([entry], replacing: true)
        guard epoch == sessionEpoch else { throw CancellationError() }
        await refresh()
    }

    static func exchangeRateDay(_ date: Date = Date()) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
