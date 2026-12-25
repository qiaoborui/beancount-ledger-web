import Foundation

/// 预算: counted by the engine, written to `budgets.bean`.
extension LocalLedgerRepository {
    /// The budgets of `day`, the ones recurring entries fill told apart.
    func budgetOverview(day: String, today: String, currency: String) async throws -> LedgerBudgetOverview {
        let report = try await budgetResponse(["date": day, "valuationCurrency": currency]).decode(LedgerBudgetReport.self)
        // Without the recurring entries every budget is an everyday one.
        let rules = (try? await recurringRules().rules) ?? []
        return LedgerBudgetOverview(report: report, rules: rules, today: today, pinned: LedgerBudgetPreference.pinned(descriptor.id))
    }

    /// The newest entries that count toward a budget, at most `limit`.
    func budgetTransactions(_ line: LedgerBudgetLine, limit: Int) async throws -> [LedgerTransaction] {
        // Tags and paying accounts are looked for here, so read more to begin with.
        let filtered = line.accounts.isEmpty || !line.tags.isEmpty || !line.paidFrom.isEmpty
        var found: [LedgerTransaction] = [], seen: Set<String> = []
        for account in line.accounts.isEmpty ? [nil] : line.accounts.map(Optional.some) {
            found += try await previewTransactions(account: account, start: line.start, end: line.end, limit: filtered ? 500 : limit)
                .filter { line.takes($0) && seen.insert($0.id).inserted }
        }
        return Array(found.enumerated().sorted { ($1.element.date, $0.offset) < ($0.element.date, $1.offset) }.map(\.element).prefix(limit))
    }

    /// `sources` are the files the engine found budgets in: one written by
    /// hand elsewhere is changed where it stands, never overruled in silence.
    func saveBudgets(_ changes: [LedgerBudgetChange], today: String, sources: [String]) async throws {
        guard !changes.isEmpty else { return }
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
            let placed = LedgerAppLayout.place(LedgerBudgetFile.path, entryText: entryText)
            let target = [placed, LedgerBudgetFile.path, LedgerAppLayout.directory + "/" + LedgerBudgetFile.path]
                .first { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) } ?? placed
            var texts: [String: LedgerBudgetFile] = [:]
            for path in Set(sources + [target]) where !path.hasPrefix("/") && !path.split(separator: "/").contains("..") {
                let url = root.appendingPathComponent(path)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
                    throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
                }
                texts[path] = LedgerBudgetFile(text: text)
            }
            var budgets = LedgerBudgetFiles(texts, target: target)
            try budgets.apply(changes, today: today)
            for (path, file) in budgets.files where file != texts[path] {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(file.text.utf8).write(to: url)
            }
            if target.hasPrefix(LedgerAppLayout.directory + "/") {
                try LedgerAppLayout.include(target, root: root, entrypoint: entrypoint)
            } else if target != entrypoint {
                try LedgerAppLayout.appendInclude(of: target, to: entrypoint, root: root)
            }
        }
    }
}
