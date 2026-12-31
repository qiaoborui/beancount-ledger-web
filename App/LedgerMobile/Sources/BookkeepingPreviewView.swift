import SwiftUI

struct BookkeepingPreviewView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let preview: PreparedBookkeepingChange
    /// Imports pass how many transactions the change writes, so the totals
    /// lead and the diff follows.
    var entryCount: Int? = nil
    let onSaved: (LedgerImportCommitResult?) -> Void
    @State private var saving = false
    @State private var error: String?

    private var visibleFiles: [LocalLedgerWorkspace.PreparedFiles.File] { Self.visibleFiles(preview) }

    static func visibleFiles(_ preview: PreparedBookkeepingChange) -> [LocalLedgerWorkspace.PreparedFiles.File] {
        // Writer receipts remain bound to the token; financial review presents
        // transaction text first and attachments afterward.
        preview.files.files.filter { !$0.path.hasPrefix(".ledger-write-receipts/") }.sorted { left, right in
            if left.path.hasSuffix(".bean") != right.path.hasSuffix(".bean") { return left.path.hasSuffix(".bean") }
            let leftDiff = diff(before: left.before, after: left.after)
            let rightDiff = diff(before: right.before, after: right.after)
            let leftIncludeOnly = isIncludeOnlyDiff(leftDiff)
            let rightIncludeOnly = isIncludeOnlyDiff(rightDiff)
            if leftIncludeOnly != rightIncludeOnly {
                return !leftIncludeOnly
            }
            if (left.before == nil) != (right.before == nil) { return left.before == nil }
            return left.path < right.path
        }
    }

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .sheet, sections: sections)
            .ledgerToast($error)
            .navigationTitle("确认账本改动")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回编辑") {
                        LedgerFeedback.light()
                        dismiss()
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        LedgerFeedback.selection()
                        Task { await save() }
                    } label: {
                        if saving {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.small)
                                Text("保存中…")
                            }
                        } else {
                            Text("确认保存")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(saving || error != nil || session.privacyShielded || session.phase != .ready)
                    .accessibilityIdentifier("bookkeeping-confirm-save")
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .ledgerPrivacyProtectedSheet()
        .onDisappear {
            if let repository = session.localRepository { Task { await repository.discardPrepared(preview) } }
        }
    }

    private var sections: [LedgerUIFormSection] {
        var checked = LedgerUIFormSection(id: "checked", items: [.content(id: "checked", LedgerUIChangeChecked(), ruled: true)]).listed
        // Its hairlines start at the words, past the mark.
        checked.rule = 36
        checked.closing = 36
        var sections = [checked]
        if let entryCount {
            sections.append(LedgerUIFormSection(id: "summary", items: [
                .content(id: "summary", LedgerUIChangePairs(pairs: [
                    .init(label: String(localized: "新增交易"), value: String(localized: "\(entryCount) 笔")),
                    .init(label: String(localized: "改动文件"), value: String(localized: "\(visibleFiles.count) 个")),
                ], identifier: "bookkeeping-import-summary")),
            ]))
        }
        for file in visibleFiles {
            let diff = file.path.hasSuffix(".bean") ? Self.diff(before: file.before, after: file.after) : nil
            sections.append(LedgerUIFormSection(id: "head-\(file.path)", items: [
                .content(id: "head-\(file.path)", LedgerUIChangeHead(path: file.path, linksOnly: diff.map(Self.isIncludeOnlyDiff) ?? false)),
            ]))
            let content: any LedgerUIFormContent = if let diff {
                LedgerUIChangeDiff(diff: diff)
            } else {
                LedgerUIChangePairs(pairs: [
                    .init(label: String(localized: "附件变更"), value: String(localized: "\(file.before?.count ?? 0) → \(file.after?.count ?? 0) 字节")),
                ], attachment: true)
            }
            sections.append(LedgerUIFormSection(id: file.path, items: [.content(id: file.path, content, ruled: diff == nil)]).listed)
        }
        return sections
    }

    static func diff(before: Data?, after: Data?) -> String {
        let old = String(decoding: before ?? Data(), as: UTF8.self).components(separatedBy: "\n")
        let new = String(decoding: after ?? Data(), as: UTF8.self).components(separatedBy: "\n")
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        return old[max(0, prefix - 2)..<prefix].map { "  " + $0 }.joined(separator: "\n")
            + "\n" + old[prefix..<(old.count - suffix)].map { "- " + $0 }.joined(separator: "\n")
            + "\n" + new[prefix..<(new.count - suffix)].map { "+ " + $0 }.joined(separator: "\n")
            + "\n" + new[(new.count - suffix)..<min(new.count, new.count - suffix + 2)].map { "  " + $0 }.joined(separator: "\n")
    }

    static func isIncludeOnlyDiff(_ diff: String) -> Bool {
        let added = diff.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("+") }
            .map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !added.isEmpty else { return false }
        return added.allSatisfy { $0.hasPrefix("include ") || $0.hasPrefix(";") }
    }

    static func commit(_ preview: PreparedBookkeepingChange, session: LedgerSession) async throws -> LedgerImportCommitResult? {
        guard session.phase == .ready, !session.privacyShielded,
              let repository = session.localRepository, repository.descriptor.id == preview.ledgerID else {
            throw BookkeepingError.expiredPreview
        }
        return try await repository.commitPrepared(preview)
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        do {
            let result = try await Self.commit(preview, session: session)
            if entryCount == nil {
                LedgerSaveNotices.post(String(localized: "已记账"))
            } else {
                LedgerSaveNotices.post(String(localized: "已导入"))
            }
            onSaved(result)
            dismiss()
            // Let the full-screen bookkeeping flow close immediately after the
            // durable write. Refreshing the ledger is independent UI work and
            // must not keep the confirmation spinner on screen.
            Task { await session.refresh() }
        } catch {
            self.error = error.localizedDescription
        }
        saving = false
    }
}
