import SwiftUI

/// 账本体检: what fixed rules find wrong in the ledger, by kind. Opening the
/// page runs it; each finding has its entries, Pilot and 不是问题.
struct LedgerCheckView: View {
    @EnvironmentObject private var session: LedgerSession

    @State private var report: LedgerCheckReport?
    @State private var errorMessage: String?
    @State private var ignored: Set<String> = []
    @State private var selected: LedgerCheckFinding?

    private struct LoadKey: Equatable {
        let revision: UUID?
        let ready: Bool
    }

    private var dismissals: LedgerCheckDismissals? {
        session.currentLocalLedgerDescriptor.map { LedgerCheckDismissals(defaults: .standard, ledgerID: $0.id.uuidString) }
    }

    private var labels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.top, 6)
                }
                if let report {
                    content(report)
                } else if errorMessage == nil {
                    LedgerLoadingView(title: String(localized: "正在检查账本"), layout: .page)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable { await load() }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("check-list")
        .terminalPageChrome(String(localized: "账本体检"), isRoot: false, showsSync: false, actions: AnyView(
            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .disabled(session.phase != .ready)
            .accessibilityLabel("重新检查")
            .accessibilityIdentifier("check-again")
        ))
        // A fix is a new revision, so the list follows it.
        .task(id: LoadKey(revision: session.localTransactionPresentationRevision,
                          ready: session.phase == .ready && !session.privacyShielded)) { await load() }
        .navigationDestination(item: $selected) { finding in
            LedgerCheckFindingView(finding: finding) { dismiss(finding) }
        }
    }

    @ViewBuilder private func content(_ report: LedgerCheckReport) -> some View {
        let groups = report.groups(ignoring: ignored)
        let shown = groups.flatMap(\.findings)
        let ignoredCount = report.findings.count - shown.count
        if shown.isEmpty {
            BalancedEmptyState(glyph: "checkmark.circle", title: String(localized: "没有发现问题"),
                               detail: String(localized: "检查了最近半年的 \(report.checked) 笔交易、余额断言和周期账单。"))
                .accessibilityIdentifier("check-clean")
        } else {
            let labels = labels
            Text("检查了最近半年的 \(report.checked) 笔交易，有 \(shown.count) 处值得看看。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .accessibilityIdentifier("check-summary")
            ForEach(groups, id: \.kind) { group in
                LedgerCardLabel(text: group.kind.title, trailing: "\(group.findings.count + report.unlisted(group.kind))")
                LedgerCard {
                    ForEach(group.findings) { finding in row(finding, labels: labels) }
                }
            }
            if session.agentIsTab, shown.count > 1 {
                Button {
                    session.askAgent(LedgerCheckQuestion.fix(shown, amounts: session.amountsVisible))
                } label: { CategoryCapsuleLabel(text: String(localized: "全部交给 Pilot"), wide: true) }
                    .buttonStyle(.plain)
                    .padding(.top, 20)
                    .accessibilityIdentifier("check-fix-all")
            }
        }
        if ignoredCount > 0 {
            Button {
                dismissals?.restore()
                ignored = []
            } label: {
                Text("已忽略 \(ignoredCount) 处，恢复显示").balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .accessibilityIdentifier("check-restore")
        }
    }

    private func row(_ finding: LedgerCheckFinding, labels: [String: String]) -> some View {
        Button { selected = finding } label: {
            LedgerCardRow(systemImage: finding.kind.systemImage, title: finding.title { labels[$0] ?? $0 },
                          detail: finding.detail(amounts: session.amountsVisible)) {
                LedgerCheckAmount(finding: finding)
            }
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
        .accessibilityIdentifier("check-finding-\(finding.kind.rawValue)")
    }

    private func dismiss(_ finding: LedgerCheckFinding) {
        selected = nil
        dismissals?.dismiss(finding.id)
        withAnimation(.snappy(duration: 0.25)) { _ = ignored.insert(finding.id) }
    }

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            let next = try await session.checkLedger()
            ignored = Set(dismissals?.ids ?? [])
            report = next
            errorMessage = nil
            // A fixed finding's page has nothing left to say.
            if let selected, !next.findings.contains(where: { $0.id == selected.id }) { self.selected = nil }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct LedgerCheckAmount: View {
    @EnvironmentObject private var session: LedgerSession
    let finding: LedgerCheckFinding

    var body: some View {
        Text(session.amountsVisible ? finding.shownAmount : "••••••")
            .balancedFont(size: LedgerType.body, weight: .medium)
            .monospacedDigit()
            .foregroundStyle(BalancedPalette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(session.amountsVisible ? finding.shownAmount : String(localized: "金额已隐藏"))
    }
}

/// One finding: why it is listed, what it is about, and what to do with it.
private struct LedgerCheckFindingView: View {
    @EnvironmentObject private var session: LedgerSession
    let finding: LedgerCheckFinding
    let onDismiss: () -> Void

    var body: some View {
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    CategoryIconCircle(systemImage: finding.kind.systemImage)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(finding.title { labels[$0] ?? $0 })
                            .balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                        Text(finding.detail(amounts: session.amountsVisible))
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LedgerCheckAmount(finding: finding)
                }
                .padding(.top, 8)
                Text(advice).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                    .padding(.top, 18)
                if !finding.transactions.isEmpty {
                    LedgerCardLabel(text: String(localized: "相关交易"))
                    LedgerCard {
                        ForEach(finding.transactions) { transaction in
                            NavigationLink { TransactionDetailView(transaction: transaction) } label: {
                                LedgerCardRow(systemImage: nil, title: name(transaction), detail: detail(transaction, labels: labels))
                            }
                            .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                            .navigationLinkIndicatorVisibility(.hidden)
                            .accessibilityIdentifier("check-transaction")
                        }
                    }
                }
                if finding.kind == .assertion || finding.kind == .recurring {
                    LedgerCard { related }.padding(.top, 24)
                }
                actions
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("check-finding")
        .terminalPageChrome(finding.kind.title, isRoot: false, showsSync: false)
    }

    private var advice: String {
        switch finding.kind {
        case .assertion: String(localized: "断言当天的余额和账本算出来的不一样，常见原因是漏记、记重或记错了账户。")
        case .recurring: String(localized: "到期的账单还没有入账。如果已经手动记过，可以在周期记账里跳过这一期。")
        case .duplicate: String(localized: "同一个账户、同样的金额、相近的日期。如果确实是两次消费，点「不是问题」。")
        case .uncategorized: String(localized: "这笔还在待分类的账户里，不会算进任何分类的统计。")
        case .unusual: String(localized: "比你在这家平时花的高很多，看看是不是小数点或金额写错了。")
        }
    }

    @ViewBuilder private var related: some View {
        if finding.kind == .assertion {
            NavigationLink { AccountDetailView(account: finding.account, currency: finding.currency) } label: {
                LedgerCardRow(systemImage: "building.columns", title: String(localized: "查看账户流水"))
            }
            .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("check-open-account")
        } else {
            NavigationLink { LedgerRecurringView() } label: {
                LedgerCardRow(systemImage: "repeat", title: String(localized: "去周期记账处理"))
            }
            .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("check-open-recurring")
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if session.agentIsTab {
                Button {
                    session.askAgent(LedgerCheckQuestion.fix(finding, amounts: session.amountsVisible))
                } label: { CategoryCapsuleLabel(text: String(localized: "让 Pilot 处理"), wide: true) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("check-fix")
            }
            Button("不是问题", action: onDismiss)
                .buttonStyle(.balanced(.quiet))
                .accessibilityIdentifier("check-dismiss")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private func name(_ transaction: LedgerTransaction) -> String {
        [transaction.payee, transaction.narration].first { !$0.isEmpty } ?? String(localized: "未命名交易")
    }

    private func detail(_ transaction: LedgerTransaction, labels: [String: String]) -> String {
        ([ImportDateText.day(transaction.date)] + transaction.postings.map { labels[$0.account] ?? $0.account }).joined(separator: " · ")
    }
}
