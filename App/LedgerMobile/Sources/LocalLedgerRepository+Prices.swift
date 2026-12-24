import Foundation

/// 汇率与价格: `prices/YYYY.bean`, the app's own price files.
extension LocalLedgerRepository {
    /// The currency the ledger's rates are kept in: its first operating
    /// currency, which a switched 估值币种 does not change.
    func operatingCurrency() async throws -> String? {
        let entrypoint = descriptor.entrypoint
        return try await workspace.withCurrentSnapshot { _, root in
            let text = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
            return text.firstMatch(of: #/(?m)^\s*option\s+"operating_currency"\s+"([A-Z][A-Z0-9'._-]*)"/#).map { String($0.1) }
        }
    }

    /// Adds the prices the ledger does not have yet, in one validated change.
    /// `replacing` also corrects a price in the app's own file. Returns how
    /// many were written; none leaves the ledger untouched.
    @discardableResult
    func savePrices(_ entries: [LedgerPriceEntry], replacing: Bool = false) async throws -> Int {
        let pending: [LedgerPriceEntry]
        if replacing {
            pending = entries
        } else {
            let wanted = Set(entries.map(\.key))
            let known = try await workspace.withCurrentSnapshot { _, root in try Self.priceKeys(in: root, among: wanted) }
            pending = entries.filter { !known.contains($0.key) }
        }
        guard !pending.isEmpty else { return 0 }
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
            for (year, added) in Dictionary(grouping: pending, by: { String($0.date.prefix(4)) }).sorted(by: { $0.key < $1.key }) {
                let path = LedgerAppLayout.place(LedgerPricesFile.path(year: year), entryText: entryText)
                let url = root.appendingPathComponent(path)
                var file = LedgerPricesFile()
                if FileManager.default.fileExists(atPath: url.path) {
                    guard let text = String(data: try Data(contentsOf: url), encoding: .utf8),
                          let existing = LedgerPricesFile(text: text) else { throw LedgerExchangeRateError.editedByHand(path) }
                    file = existing
                }
                file = LedgerPricesFile(entries: file.entries + added)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(file.text.utf8).write(to: url)
                if path.hasPrefix(LedgerAppLayout.directory + "/") {
                    try LedgerAppLayout.include(path, root: root, entrypoint: entrypoint)
                } else {
                    try LedgerAppLayout.appendInclude(of: path, to: entrypoint, root: root)
                }
            }
        }
        return pending.count
    }

    /// Which of `wanted` some ledger file already has, whoever wrote it.
    private static func priceKeys(in root: URL, among wanted: Set<LedgerPriceEntry.Key>) throws -> Set<LedgerPriceEntry.Key> {
        var found: Set<LedgerPriceEntry.Key> = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "bean" else { continue }
            try Task.checkCancellation()
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8), text.contains("price") else { continue }
            text.enumerateLines { line, _ in
                if let key = LedgerPriceEntry(line: line)?.key, wanted.contains(key) { found.insert(key) }
            }
        }
        return found
    }
}
