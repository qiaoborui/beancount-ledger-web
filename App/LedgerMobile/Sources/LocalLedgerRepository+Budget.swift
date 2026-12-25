import Foundation

/// 预算: counted by the engine, written to `budgets.bean`.
extension LocalLedgerRepository {
    func budget(month: String, today: String, currency: String) async throws -> LedgerBudgetReport {
        try await budgetResponse(["month": month, "today": today, "valuationCurrency": currency]).decode(LedgerBudgetReport.self)
    }

    /// The month with its fixed budgets told from the everyday ones.
    func budgetOverview(month: String, today: String, currency: String) async throws -> LedgerBudgetOverview {
        let report = try await budget(month: month, today: today, currency: currency)
        // Without the recurring entries every budget is an everyday one.
        let rules = (try? await recurringRules().rules) ?? []
        return LedgerBudgetOverview(report: report, rules: rules, today: today)
    }

    /// `sources` are the files the engine found budgets in: one written by
    /// hand elsewhere is changed where it stands, never overruled in silence.
    func saveBudgets(_ changes: [LedgerBudgetChange], month: String, scope: LedgerBudgetScope, sources: [String]) async throws {
        guard !changes.isEmpty else { return }
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
            let placed = LedgerAppLayout.place(LedgerBudgetFile.path, entryText: entryText)
            let target = [placed, LedgerBudgetFile.path, LedgerAppLayout.directory + "/" + LedgerBudgetFile.path]
                .first { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) } ?? placed
            var files: [String: LedgerBudgetFile] = [target: LedgerBudgetFile()]
            for path in Set(sources + [target]) where !path.hasPrefix("/") && !path.split(separator: "/").contains("..") {
                let url = root.appendingPathComponent(path)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
                    throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
                }
                files[path] = LedgerBudgetFile(text: text)
            }
            let before = files
            LedgerBudgetFile.apply(changes, month: month, scope: scope, files: &files, target: target)
            for (path, file) in files where file != before[path] {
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
