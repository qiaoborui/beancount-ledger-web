import SwiftUI

/// Hiding an account or bringing it back: the write in flight, and what the
/// page's toast says of the last one.
struct LedgerAccountHiding {
    struct Notice {
        var message: String
        /// The account just hidden, which the toast can bring back.
        var undo: (account: String, label: String)?
        var failed = false
    }

    var saving = false
    var notice: Notice?

    @MainActor
    static func set(_ hidden: Bool, account: String, label: String, session: LedgerSession) async -> LedgerAccountHiding {
        do {
            try await session.setAccountHidden(hidden, account: account)
            LedgerFeedback.selection()
            return LedgerAccountHiding(notice: hidden
                ? Notice(message: String(localized: "已隐藏“\(label)”"), undo: (account, label))
                : Notice(message: String(localized: "已恢复显示“\(label)”")))
        } catch is CancellationError {
            return LedgerAccountHiding()
        } catch {
            return LedgerAccountHiding(notice: Notice(message: error.localizedDescription, failed: true))
        }
    }

    @MainActor
    func toast(clear: @escaping @MainActor () -> Void, undo: @escaping @MainActor ((account: String, label: String)) -> Void) -> LedgerToast? {
        guard let notice else { return nil }
        let action = notice.undo.map { target in
            LedgerToast.Action(title: String(localized: "撤销")) {
                clear()
                undo(target)
            }
        }
        return LedgerToast(message: notice.message, style: notice.failed ? .failure : .confirmed, action: action, onDismiss: clear)
    }
}

/// 已隐藏: the accounts off the pages and out of the statistics, and the way back.
struct HiddenAccountsView: View {
    private struct Opened: Hashable {
        let account: String
        let currency: String
    }

    @EnvironmentObject private var session: LedgerSession
    @State private var hiding = LedgerAccountHiding()
    @State private var opened: Opened?

    var body: some View {
        LedgerUICardFormPage(identifier: "hidden-accounts-page", margin: 20, top: 8, bottom: 32, parts: parts)
            .terminalPageChrome(String(localized: "已隐藏"), isRoot: false, showsSync: false)
            .navigationDestination(item: $opened) { AccountDetailView(account: $0.account, currency: $0.currency) }
            .ledgerToast(hiding.toast(clear: { hiding.notice = nil }, undo: { _ in }))
    }

    private var parts: [LedgerUICardPart] {
        let accounts = (session.ledger?.accounts ?? []).filter(\.isHidden)
        guard !accounts.isEmpty else {
            return [.card(id: "none", [.entry(LedgerUICardEntry(id: "hidden-accounts-none", title: String(localized: "没有隐藏的账户"), dimmed: true))])]
        }
        return [
            .card(id: "accounts", accounts.map(entry)),
            .note(id: "note", String(localized: "这些账户不算进净资产、投资、流水、报表和预算，账本里的记录都还在。")),
        ]
    }

    private func entry(_ account: LedgerAccount) -> LedgerUICardItem {
        .entry(LedgerUICardEntry(
            id: "hidden-account-" + account.account, symbol: AccountGroupSymbol.symbol(for: account.group), title: account.label,
            detail: account.account, mark: LedgerUICardEntry.Mark(symbol: "ellipsis", size: 15, token: .meta), enabled: !hiding.saving,
            menu: [String(localized: "恢复显示"), String(localized: "查看账户")],
            choose: LedgerUIFormAction { index in
                if index == 0 { restore(account) } else { opened = Opened(account: account.account, currency: account.currency) }
            }))
    }

    private func restore(_ account: LedgerAccount) {
        guard !hiding.saving else { return }
        hiding.saving = true
        Task { hiding = await LedgerAccountHiding.set(false, account: account.account, label: account.label, session: session) }
    }
}
