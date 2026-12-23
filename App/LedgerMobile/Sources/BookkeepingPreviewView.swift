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
            List {
                Section {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("完整账本校验通过").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                            Text("本地 Beancount 引擎已验证复式记账平衡与语法规范。")
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .foregroundStyle(BalancedPalette.income)
                    .padding(.vertical, 4)
                }

                if let entryCount {
                    Section {
                        VStack(alignment: .leading, spacing: 0) {
                            summaryRow(String(localized: "新增交易"), String(localized: "\(entryCount) 笔"))
                            summaryRow(String(localized: "改动文件"), String(localized: "\(visibleFiles.count) 个"))
                        }
                        .padding(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(BalancedPalette.sunken)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("bookkeeping-import-summary")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

                if let error {
                    Section {
                        StatusBanner(message: error) { self.error = nil }
                    }
                }

                ForEach(visibleFiles) { file in
                    let diffString = file.path.hasSuffix(".bean") ? Self.diff(before: file.before, after: file.after) : ""
                    let isIncludeOnly = file.path.hasSuffix(".bean") && Self.isIncludeOnlyDiff(diffString)
                    Section {
                        if file.path.hasSuffix(".bean") {
                            DiffCodeBlock(diffString: diffString)
                                .accessibilityIdentifier("bookkeeping-file-diff")
                        } else {
                            HStack {
                                Text("附件变更").balancedFont(size: LedgerType.body)
                                Spacer()
                                Text("\(file.before?.count ?? 0) → \(file.after?.count ?? 0) 字节")
                                    .balancedMono(size: LedgerType.note)
                                    .foregroundStyle(BalancedPalette.meta)
                            }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(file.path).balancedMono(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                            if isIncludeOnly {
                                Text("（入口关联引用）").balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                            }
                        }
                        .listRowBackground(BalancedPalette.page)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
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

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
            Spacer(minLength: 12)
            Text(value).balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
        }
        .padding(.vertical, 5)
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

private struct DiffCodeBlock: View {
    let diffString: String

    private var lines: [String] {
        diffString.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    diffLineView(line)
                }
            }
            .padding(.vertical, 6)
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func diffLineView(_ line: String) -> some View {
        let isAdded = line.hasPrefix("+")
        let isRemoved = line.hasPrefix("-")

        HStack(alignment: .top, spacing: 6) {
            Text(isAdded ? "+" : (isRemoved ? "-" : " "))
                .balancedMono(size: LedgerType.tiny, weight: .medium)
                .foregroundStyle(isAdded ? BalancedPalette.income : (isRemoved ? BalancedPalette.expense : BalancedPalette.meta))
                .frame(width: 12)

            Text(line.count >= 2 ? String(line.dropFirst(2)) : line)
                .balancedMono(size: LedgerType.note)
                .foregroundStyle(isAdded ? BalancedPalette.income : (isRemoved ? BalancedPalette.expense : BalancedPalette.ink))
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
