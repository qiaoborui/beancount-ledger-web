import SwiftUI

// Pieces of 记一笔: the date and tag sheets, and the sheet that shows what is
// about to be written.

// MARK: - Date and tags

struct ManualEntryDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var date: Date

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, bottom: 0, parts: [
                .content(id: "day", LedgerUIDayCalendar(date: date, pick: LedgerUIFormAction { date = $0 })),
            ])
            .onChange(of: date) { dismiss() }
            .navigationTitle("选择日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("昨天") { date = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? date; dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.height(480), .large])
        .presentationDragIndicator(.visible)
    }
}

/// The entry's tags: the ledger's own to pick from, and a field for a new one.
struct ManualEntryTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var tags: [String]
    /// Most used first.
    let known: [String]
    /// For a page whose carets are in its ink.
    var inked = false

    @State private var text = ""
    @State private var errorMessage: String?

    private var choices: [String] { tags.filter { !known.contains($0) } + known.prefix(40) }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, top: LedgerSpace.page, bottom: LedgerSpace.page, parts: parts)
            .navigationTitle("标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { if text.isEmpty || add() { dismiss() } }
                        .accessibilityIdentifier("manual-entry-tag-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .content(id: "field", LedgerUITagField(text: text, inked: inked, change: LedgerUIFormAction { text = $0 }, add: LedgerUIFormAction { add() })),
        ]
        if let errorMessage {
            parts.append(.content(id: "error", LedgerUIFormWords(text: errorMessage, token: .expense, insets: .zero), gap: LedgerSpace.card))
        }
        parts.append(.content(id: "tags", LedgerUITagGrid(tags: choices, chosen: Set(tags), toggle: LedgerUIFormAction { tag in
            LedgerFeedback.selection()
            if tags.contains(tag) { tags.removeAll { $0 == tag } } else { set(tags + [tag]) }
        }), gap: LedgerSpace.card))
        return parts
    }

    @discardableResult
    private func add() -> Bool {
        do {
            guard set(tags + (try LedgerTagRules.parse(text))) else { return false }
            text = ""
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    private func set(_ values: [String]) -> Bool {
        do {
            tags = try LedgerTagRules.validating(values)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

// MARK: - Confirming

struct ManualEntryConfirmation: Identifiable {
    struct Route {
        let amount: Decimal
        let currency: String
        let from: String
        let to: String
    }

    let id = UUID()
    let entry: LedgerTransactionEntry
    /// nil for a ledger that is not on this device, which checks on writing.
    let preview: PreparedBookkeepingChange?
    /// nil for an entry written posting by posting.
    let route: Route?
}

/// The last look before a new entry is written: what it says, and the text
/// the ledger file gains.
struct ManualEntryConfirmView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    let confirmation: ManualEntryConfirmation
    let onSave: (LedgerTransactionEntry) async throws -> Void
    let onSaved: () -> Void

    @State private var saving = false
    @State private var errorMessage: String?
    /// A failed write used the prepared change up; it has to be prepared again.
    @State private var spent = false
    @State private var height: CGFloat = 460

    var body: some View {
        LedgerUICardFormPage(
            margin: LedgerSpace.page, top: 32, bottom: 0, parts: parts, measured: { height = $0 },
            host: { _ in AnyView(StatusBanner(message: errorMessage ?? "")) })
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(BalancedPalette.page.ignoresSafeArea())
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled(saving)
            .onDisappear {
                if let preview = confirmation.preview, let repository = session.localRepository {
                    Task { await repository.discardPrepared(preview) }
                }
            }
    }

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if confirmation.preview != nil { parts.append(.content(id: "checked", LedgerUIEntryVerdict(text: String(localized: "账本校验通过")))) }
        parts.append(.content(id: "summary", summary, gap: LedgerSpace.card))
        if let errorMessage { parts.append(.hosted(id: "error", key: errorMessage, gap: LedgerSpace.card)) }
        for file in files {
            parts.append(.content(id: "file-" + file.path, LedgerUIEntrySource(path: file.path, lines: file.lines), gap: LedgerSpace.medium))
        }
        parts.append(.content(id: "save", LedgerUIEntryButton(
            id: "bookkeeping-confirm-save", title: saving ? String(localized: "保存中…") : String(localized: "写入账本"), busy: saving,
            enabled: !spent && !session.privacyShielded && session.phase == .ready, insets: .zero,
            tap: LedgerUIFormAction { Task { await save() } }), gap: LedgerSpace.page))
        parts.append(.content(id: "back", LedgerUIEntryButton(
            id: "bookkeeping-confirm-back", title: String(localized: "返回修改"), look: .words, enabled: !saving, insets: .zero,
            tap: LedgerUIFormAction { dismiss() })))
        return parts
    }

    private var summary: LedgerUIEntrySummary {
        let entry = confirmation.entry
        func line(_ words: [String]) -> String { words.filter { !$0.isEmpty }.joined(separator: " · ") }
        guard let route = confirmation.route else {
            return LedgerUIEntrySummary(title: line([entry.payee, entry.narration]),
                                        caption: String(localized: "\(entry.date) · \(entry.postings.count) 条分录"))
        }
        return LedgerUIEntrySummary(
            route: .init(symbol: ManualEntryDefaults.currencySymbol(route.currency), amount: ManualEntryView.amountText(route.amount),
                         from: route.from, to: route.to),
            title: "", caption: line([entry.date, entry.payee, route.to == entry.narration ? "" : entry.narration]))
    }

    private var files: [(path: String, lines: String)] {
        guard let preview = confirmation.preview else { return [] }
        return BookkeepingPreviewView.visibleFiles(preview).compactMap { file in
            guard file.path.hasSuffix(".bean") else { return nil }
            let added = BookkeepingPreviewView.diff(before: file.before, after: file.after)
                .components(separatedBy: "\n").filter { $0.hasPrefix("+ ") }.map { String($0.dropFirst(2)) }
            let lines = added.joined(separator: "\n").trimmingCharacters(in: .newlines)
            return lines.isEmpty ? nil : (file.path, Self.narrowed(lines))
        }
    }

    /// The writer aligns amounts far to the right; pulls them in by the same
    /// distance on every line so they show beside their accounts on a phone.
    private static func narrowed(_ text: String) -> String {
        let posting = /^(\s+[A-Z]\S*:\S+)(\s{2,})(\S.*)$/
        let lines = text.components(separatedBy: "\n")
        let surplus = max(0, (lines.compactMap { $0.wholeMatch(of: posting)?.2.count }.min() ?? 2) - 2)
        return lines.map { line in
            guard let match = line.wholeMatch(of: posting) else { return line }
            return String(match.1 + match.2.dropLast(surplus) + match.3)
        }.joined(separator: "\n")
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            if let preview = confirmation.preview {
                _ = try await BookkeepingPreviewView.commit(preview, session: session)
                LedgerSaveNotices.post(String(localized: "已记账"))
                // The entry is written; reading the ledger again must not
                // hold the page open.
                Task { await session.refresh() }
            } else {
                try await onSave(confirmation.entry)
            }
            LedgerFeedback.success()
            onSaved()
        } catch {
            LedgerFeedback.error()
            spent = confirmation.preview != nil
            errorMessage = error.localizedDescription
        }
    }
}
