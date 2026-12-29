import SwiftUI

/// A category's own sheet: its symbol and name, both changed in place, its
/// transactions, and closing or reopening it.
struct CategoryEditorView: View {
    let account: LedgerAccount
    let kind: CategoryKind
    /// Hands the category to Pilot's sheet; nil where the ledger has no Pilot.
    var onAskPilot: (() -> Void)?

    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: String
    @State private var saving = false
    @State private var confirmsClosing = false
    @State private var errorMessage: String?
    /// The currency the category's transactions are open in.
    @State private var history: String?

    init(account: LedgerAccount, kind: CategoryKind, onAskPilot: (() -> Void)?) {
        self.account = account
        self.kind = kind
        self.onAskPilot = onAskPilot
        _name = State(initialValue: account.label)
        _icon = State(initialValue: LedgerCategoryList.icon(for: account, kind: kind))
    }

    private var today: String { LedgerDateRange.format(Date()) }

    private var edit: LedgerAccountOperation? {
        LedgerCategoryList.edit(account, name: name, icon: icon, kind: kind, date: today)
    }

    private var isEditable: Bool { !session.isReadOnlyLedger }

    /// The currency the category's history opens in.
    private var historyCurrency: String? {
        switch session.ledger?.resolveExternalAccount(account.account, currency: "") {
        case let .resolved(target): target.currency
        default: session.ledger?.valuationCurrency
        }
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: 20, top: 16, bottom: 32, parts: parts)
            .ledgerToast($errorMessage)
            .navigationDestination(item: $history) { currency in AccountDetailView(account: account.account, currency: currency) }
            .navigationTitle("编辑分类")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "正在保存..." : "保存") {
                        if let edit { Task { await apply(edit) } }
                    }
                    .fontWeight(.semibold)
                    .disabled(saving || !isEditable || edit == nil || !LedgerCategoryList.isValidName(name))
                    .accessibilityIdentifier("category-edit-save")
                }
            }
            .confirmationDialog("停用「\(account.label)」？", isPresented: $confirmsClosing, titleVisibility: .visible) {
                Button("停用", role: .destructive) {
                    Task { await apply(.init(kind: .disable, date: today, account: account.account)) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("以后记账不再出现这个分类，已有的交易不变，随时可以重新启用。")
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var parts: [LedgerUICardPart] {
        let named = !name.contains("/")
        var parts: [LedgerUICardPart] = [
            .content(id: "emblem", LedgerUIEmblem(symbol: icon)),
            .content(id: "name", LedgerUIInputBox(
                id: "category-edit-name", placeholder: String(localized: "分类名称"), text: name, kind: .words, size: LedgerType.title, strong: true,
                centered: true, enabled: isEditable && !saving, change: LedgerUIFormAction { name = $0 }), gap: 14),
            .content(id: "path", LedgerUILine(text: named ? account.account : String(localized: "名称不能包含「/」"),
                                              token: named ? .meta : .expense, centered: true), gap: 14),
        ]
        if isEditable {
            // Three rows that scroll sideways, so the actions under them stay
            // on the first screen.
            parts.append(.label(String(localized: "图标")))
            parts.append(.content(id: "icons", LedgerUISymbolStrip(
                symbols: CategoryIconCatalog.choices(including: LedgerCategoryList.icon(for: account, kind: kind)), chosen: icon, enabled: !saving,
                choose: LedgerUIFormAction {
                    LedgerFeedback.selection()
                    icon = $0
                })))
        }
        if !actions.isEmpty { parts.append(.card(id: "actions", actions, gap: 24)) }
        return parts
    }

    private var actions: [LedgerUICardItem] {
        var rows: [LedgerUICardItem] = []
        if let currency = historyCurrency {
            rows.append(.entry(LedgerUICardEntry(id: "category-edit-history", symbol: "list.bullet", title: String(localized: "查看流水"), chevron: true,
                                                 enabled: !saving, tap: LedgerUIFormAction { history = currency })))
        }
        guard isEditable else { return rows }
        if let onAskPilot {
            rows.append(.entry(LedgerUICardEntry(id: "category-edit-pilot", symbol: "arrow.triangle.merge", title: String(localized: "合并、移动或拆分"),
                                                 detail: String(localized: "让 Pilot 连同已有交易一起改"), chevron: true, enabled: !saving,
                                                 tap: LedgerUIFormAction { onAskPilot() })))
        }
        rows.append(.entry(LedgerUICardEntry(
            id: "category-edit-toggle", symbol: account.active ? "archivebox" : "arrow.uturn.backward",
            title: account.active ? String(localized: "停用分类") : String(localized: "重新启用"), enabled: !saving, tap: LedgerUIFormAction {
                if account.active { confirmsClosing = true } else {
                    Task { await apply(.init(kind: .enable, date: today, account: account.account)) }
                }
            })))
        return rows
    }

    private func apply(_ operation: LedgerAccountOperation) async {
        guard !saving else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            try await session.applyAccountOperations([operation])
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
