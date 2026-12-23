import Foundation

/// 事件: `events.bean`, read and written like the recurring entries.
extension LocalLedgerRepository {
    func events() async throws -> LedgerEventsSnapshot {
        let entrypoint = descriptor.entrypoint
        return try await workspace.withCurrentSnapshot { revision, root in
            let file = try Self.eventsFile(in: root, entrypoint: entrypoint).file
            return LedgerEventsSnapshot(revisionID: revision.id, records: file.records, unreadableCount: file.unreadableCount)
        }
    }

    /// `isNew` refuses a tag that already has a directive instead of
    /// replacing it.
    func saveEvent(_ record: LedgerEventRecord, isNew: Bool = false) async throws {
        try await editEvents { file in
            if isNew, file.records.contains(where: { $0.tag == record.tag }) { throw LedgerEventError.tagTaken(record.tag) }
            try file.save(record)
        }
    }

    /// Takes the name and dates away; the transactions keep their tag.
    func removeEvent(tag: String) async throws {
        try await editEvents { try $0.remove(tag: tag) }
    }

    private func editEvents(_ change: @escaping @Sendable (inout LedgerEventsFile) throws -> Void) async throws {
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            var (path, file) = try Self.eventsFile(in: root, entrypoint: entrypoint)
            try change(&file)
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.text.utf8).write(to: url)
            if path.hasPrefix(LedgerAppLayout.directory + "/") {
                try LedgerAppLayout.include(path, root: root, entrypoint: entrypoint)
            } else {
                try LedgerAppLayout.appendInclude(of: path, to: entrypoint, root: root)
            }
        }
    }

    /// Where the events are, or go when there are none yet; a file already at
    /// the other place wins, so a changed layout never hides it.
    private static func eventsFile(in root: URL, entrypoint: String) throws -> (path: String, file: LedgerEventsFile) {
        let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
        let placed = LedgerAppLayout.place(LedgerEventsFile.path, entryText: entryText)
        for path in [placed, LedgerEventsFile.path, LedgerAppLayout.directory + "/" + LedgerEventsFile.path] {
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
                throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
            }
            return (path, LedgerEventsFile(text: text))
        }
        return (placed, LedgerEventsFile())
    }
}
