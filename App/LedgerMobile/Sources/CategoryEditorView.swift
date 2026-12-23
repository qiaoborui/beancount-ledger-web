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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }
                            .padding(.bottom, 8)
                    }
                    header
                    if isEditable {
                        LedgerCardLabel(text: String(localized: "图标"))
                        iconGrid
                    }
                    actions.padding(.top, 24)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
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

    private var header: some View {
        VStack(spacing: 14) {
            CategoryIconCircle(systemImage: icon, size: 76)
                .contentTransition(.symbolEffect(.replace))
            TextField("分类名称", text: $name)
                .balancedFont(size: LedgerType.title, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .multilineTextAlignment(.center)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .disabled(!isEditable || saving)
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                .accessibilityIdentifier("category-edit-name")
            if name.contains("/") {
                Text("名称不能包含「/」").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
            } else {
                Text(verbatim: account.account).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
    }

    private var iconGrid: some View {
        // Three rows that scroll sideways, opened at the current symbol, so the
        // actions under them stay on the first screen.
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(48), spacing: 8), count: 3), spacing: 10) {
                    ForEach(CategoryIconCatalog.choices(including: LedgerCategoryList.icon(for: account, kind: kind)), id: \.self) { symbol in
                        let selected = symbol == icon
                        Button {
                            LedgerFeedback.selection()
                            withAnimation(.easeOut(duration: 0.15)) { icon = symbol }
                        } label: {
                            CategoryIconCircle(systemImage: symbol, style: selected ? .selected : .plain, size: 48)
                                .contentShape(Circle())
                        }
                        .buttonStyle(CategoryTilePressStyle())
                        .disabled(saving)
                        .accessibilityLabel(Text(verbatim: symbol))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("category-icon-\(symbol)")
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.hidden)
            .frame(height: 188)
            .ledgerCardSurface(cornerRadius: LedgerRound.card)
            .clipShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
            .onAppear { proxy.scrollTo(icon, anchor: .center) }
        }
    }

    private var actions: some View {
        LedgerCard {
            if let currency = historyCurrency {
                NavigationLink {
                    AccountDetailView(account: account.account, currency: currency)
                } label: {
                    LedgerCardRow(systemImage: "list.bullet", title: String(localized: "查看流水"))
                }
                .buttonStyle(LedgerCardPressStyle())
                .accessibilityIdentifier("category-edit-history")
            }
            if isEditable, let onAskPilot {
                Button(action: onAskPilot) {
                    LedgerCardRow(systemImage: "arrow.triangle.merge", title: String(localized: "合并、移动或拆分"),
                                  detail: String(localized: "让 Pilot 连同已有交易一起改"))
                }
                .buttonStyle(LedgerCardPressStyle())
                .accessibilityIdentifier("category-edit-pilot")
            }
            if isEditable {
                Button {
                    if account.active { confirmsClosing = true } else {
                        Task { await apply(.init(kind: .enable, date: today, account: account.account)) }
                    }
                } label: {
                    LedgerCardRow(systemImage: account.active ? "archivebox" : "arrow.uturn.backward",
                                  title: account.active ? String(localized: "停用分类") : String(localized: "重新启用")) {}
                }
                .buttonStyle(LedgerCardPressStyle())
                .accessibilityIdentifier("category-edit-toggle")
            }
        }
        .disabled(saving)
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
