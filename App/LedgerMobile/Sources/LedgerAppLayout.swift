import Foundation

/// Where the app writes into a ledger, mirroring the engine's rule
/// (`server/internal/app/layout.go`): a ledger whose entry file includes the
/// app's month files (`transactions/YYYY/MM.bean`) is laid out the app's way
/// at its root; any other ledger is the user's own layout, and what the app
/// adds goes under `beanpilot/`, reached by one include of its index.
enum LedgerAppLayout {
    static let directory = "beanpilot"
    static let indexName = "index.bean"

    static func isManaged(entryText: String) -> Bool {
        !entryText.components(separatedBy: .newlines).contains { line in
            line.range(of: #"^[ \t]*include[ \t]+"transactions/\d{4}/\d{2}\.bean"[ \t]*$"#,
                       options: .regularExpression) != nil
        }
    }

    /// A path relative to the ledger root, spelled for a root layout, placed
    /// in the layout of the ledger with this entry file.
    static func place(_ relativePath: String, entryText: String) -> String {
        isManaged(entryText: entryText) ? directory + "/" + relativePath : relativePath
    }

    /// Makes `relativePath` (relative to the ledger root, inside the
    /// subtree) reachable from the entry file: listed in the subtree's index,
    /// which is created and included from the entry file when missing.
    static func include(_ relativePath: String, root: URL, entrypoint: String) throws {
        let index = directory + "/" + indexName
        let indexURL = root.appendingPathComponent(index)
        if !FileManager.default.fileExists(atPath: indexURL.path) {
            try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Ledger content, the same bytes the engine writes; not UI text.
            let header = "; BeanPilot 写入的交易、账户和导入账单都在这个目录里。\n; 入口文件只 include 这一个文件，其余结构保持你自己的。\n"
            try Data(header.utf8).write(to: indexURL)
        }
        try appendInclude(of: index, to: entrypoint, root: root)
        try appendInclude(of: relativePath, to: index, root: root)
    }

    /// Appends `include "<target relative to parent's folder>"` to parent
    /// unless the line is already there.
    static func appendInclude(of target: String, to parent: String, root: URL) throws {
        let parentURL = root.appendingPathComponent(parent)
        let line = "include \"\(relative(target, from: parent))\""
        let existing = (try? String(contentsOf: parentURL, encoding: .utf8)) ?? ""
        if existing.components(separatedBy: .newlines)
            .contains(where: { $0.trimmingCharacters(in: .whitespaces) == line }) { return }
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try Data((existing + separator + line + "\n").utf8).write(to: parentURL)
    }

    /// `target` relative to the folder holding `file`, both relative to the
    /// ledger root.
    static func relative(_ target: String, from file: String) -> String {
        let base = file.split(separator: "/").dropLast()
        var parts = target.split(separator: "/")[...]
        var common = 0
        while common < base.count, common < parts.count - 1, base[common] == parts[common] { common += 1 }
        parts = parts.dropFirst(common)
        return (Array(repeating: "..", count: base.count - common) + parts.map(String.init)).joined(separator: "/")
    }
}
