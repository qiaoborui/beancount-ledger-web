import SwiftUI

// Pieces of 记一笔: the keypad, the date and tag sheets, and the sheet that
// shows what is about to be written.

/// A 44pt round button of the entry pages' top bar.
struct ManualEntryRoundGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(BalancedPalette.ink)
            .frame(width: 44, height: 44)
            .background(BalancedPalette.sunken, in: Circle())
            .contentShape(Circle())
    }
}

/// Digits, plus and minus, and the action, which is two keys tall and turns
/// into `=` while a sum is waiting.
struct ManualEntryKeypadView: View {
    let actionTitle: String
    let saving: Bool
    let keyHeight: CGFloat
    let edit: ((inout ManualEntryKeypad) -> Void) -> Void
    let onAction: () -> Void

    private let gap: CGFloat = 6

    var body: some View {
        HStack(spacing: gap) {
            VStack(spacing: gap) { digit("7"); digit("4"); digit("1"); digit(".") }
            VStack(spacing: gap) { digit("8"); digit("5"); digit("2"); digit("0") }
            VStack(spacing: gap) { digit("9"); digit("6"); digit("3"); delete }
            VStack(spacing: gap) {
                sign("+", symbol: "plus", label: String(localized: "加"))
                sign("-", symbol: "minus", label: String(localized: "减"))
                action
            }
        }
    }

    private func digit(_ digit: String) -> some View {
        Button { press { $0.appendDigit(digit) } } label: {
            Text(digit).balancedFont(size: LedgerType.title, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .modifier(ManualEntryKeyGround(height: keyHeight, color: BalancedPalette.sunken))
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityLabel(digit == "." ? String(localized: "小数点") : digit)
        .accessibilityIdentifier("manual-entry-key-\(digit)")
    }

    private func sign(_ operation: String, symbol: String, label: String) -> some View {
        Button { press { $0.appendOperator(operation) } } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(BalancedPalette.ink)
                .modifier(ManualEntryKeyGround(height: keyHeight, color: BalancedPalette.well))
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier("manual-entry-key-\(symbol)")
    }

    private var delete: some View {
        Image(systemName: "delete.left").font(.system(size: 18))
            .foregroundStyle(BalancedPalette.ink)
            .modifier(ManualEntryKeyGround(height: keyHeight, color: BalancedPalette.sunken))
            .onTapGesture { press { $0.deleteLast() } }
            .onLongPressGesture(minimumDuration: 0.4) { press { $0.clear() } }
            .accessibilityElement()
            .accessibilityLabel("删除")
            .accessibilityAddTraits([.isButton, .isKeyboardKey])
            .accessibilityAction { press { $0.deleteLast() } }
            .accessibilityAction(named: "清空") { press { $0.clear() } }
            .accessibilityIdentifier("manual-entry-key-delete")
    }

    private var action: some View {
        Button(action: onAction) {
            ZStack {
                if saving {
                    ProgressView().tint(BalancedPalette.onFill)
                } else {
                    Text(actionTitle)
                        .balancedFont(size: LedgerType.title, weight: .semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 6)
                        .contentTransition(.opacity)
                }
            }
            .foregroundStyle(BalancedPalette.onFill)
            .modifier(ManualEntryKeyGround(height: keyHeight * 2 + gap, color: BalancedPalette.fill))
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityLabel(saving ? String(localized: "正在验证并保存") : actionTitle == "=" ? String(localized: "等于") : actionTitle)
        .accessibilityIdentifier("transaction-edit-save")
    }

    private func press(_ change: (inout ManualEntryKeypad) -> Void) {
        LedgerFeedback.light()
        edit(change)
    }
}

private struct ManualEntryKeyGround: ViewModifier {
    let height: CGFloat
    let color: Color

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(color, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
    }
}

// MARK: - Date and tags

struct ManualEntryDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var date: Date

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker("日期", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(BalancedPalette.ink)
                    .labelsHidden()
                    .padding(.horizontal, LedgerSpace.page)
                    .onChange(of: date) { dismiss() }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(BalancedPalette.page)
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

    @State private var text = ""
    @State private var errorMessage: String?

    private var choices: [String] { tags.filter { !known.contains($0) } + known.prefix(40) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LedgerSpace.card) {
                    HStack(spacing: LedgerSpace.small) {
                        TextField("新标签", text: $text)
                            .balancedFont(size: LedgerType.body)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit { add() }
                            .accessibilityIdentifier("manual-entry-tag-field")
                        if !text.isEmpty {
                            Button("添加") { add() }.buttonStyle(.plain)
                                .balancedFont(size: LedgerType.body, weight: .medium)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                    .foregroundStyle(BalancedPalette.ink)
                    .padding(.horizontal, LedgerSpace.card)
                    .frame(minHeight: 52)
                    .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                    if let errorMessage {
                        Text(errorMessage).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(choices, id: \.self) { tag in
                            let selected = tags.contains(tag)
                            Button {
                                LedgerFeedback.selection()
                                if selected { tags.removeAll { $0 == tag } } else { set(tags + [tag]) }
                            } label: {
                                Text(verbatim: "#\(tag)")
                                    .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                                    .lineLimit(1)
                                    .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.ink)
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(selected ? BalancedPalette.mark : BalancedPalette.sunken, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .padding(LedgerSpace.page)
            }
            .background(BalancedPalette.page)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if confirmation.preview != nil {
                    Label("账本校验通过", systemImage: "checkmark")
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(BalancedPalette.income)
                        .padding(.bottom, LedgerSpace.card)
                }
                summary
                if let errorMessage {
                    StatusBanner(message: errorMessage).padding(.top, LedgerSpace.card)
                }
                ForEach(files, id: \.path) { file in
                    source(file.path, file.lines).padding(.top, LedgerSpace.medium)
                }
                Button(action: { Task { await save() } }) {
                    HStack(spacing: LedgerSpace.small) {
                        if saving { ProgressView().tint(BalancedPalette.onFill) }
                        Text(saving ? "保存中…" : "写入账本")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.balanced(.primary))
                .disabled(saving || spent || session.privacyShielded || session.phase != .ready)
                .accessibilityIdentifier("bookkeeping-confirm-save")
                .padding(.top, LedgerSpace.page)
                Button("返回修改") { dismiss() }
                    .buttonStyle(.plain)
                    .balancedFont(size: LedgerType.body)
                    .foregroundStyle(BalancedPalette.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .disabled(saving)
                    .accessibilityIdentifier("bookkeeping-confirm-back")
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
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

    @ViewBuilder
    private var summary: some View {
        let entry = confirmation.entry
        VStack(alignment: .leading, spacing: 4) {
            if let route = confirmation.route {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(ManualEntryDefaults.currencySymbol(route.currency))
                        .balancedFont(size: LedgerType.title, weight: .medium, relativeTo: .title)
                        .foregroundStyle(BalancedPalette.meta)
                    Text(ManualEntryView.amountText(route.amount))
                        .balancedFont(size: LedgerType.entry, weight: .semibold, relativeTo: .largeTitle)
                        .monospacedDigit()
                        .tracking(-1)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                }
                HStack(spacing: 6) {
                    Text(route.from)
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).accessibilityLabel("到")
                    Text(route.to)
                }
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                Text([entry.date, entry.payee, route.to == entry.narration ? "" : entry.narration]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            } else {
                Text([entry.payee, entry.narration].filter { !$0.isEmpty }.joined(separator: " · "))
                    .balancedFont(size: LedgerType.title, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Text("\(entry.date) · \(entry.postings.count) 条分录")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .accessibilityElement(children: .combine)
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

    private func source(_ path: String, _ lines: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(path).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(lines).balancedMono(size: LedgerType.note).lineSpacing(4).foregroundStyle(BalancedPalette.ink)
                    .fixedSize()
                    .accessibilityIdentifier("bookkeeping-file-diff")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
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
