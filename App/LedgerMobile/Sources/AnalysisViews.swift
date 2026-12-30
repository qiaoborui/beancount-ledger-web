import Charts
import SwiftUI

enum LedgerAnalysisKind: String, CaseIterable, Hashable {
    case incomeExpense
    case investments

    var title: String {
        switch self {
        case .incomeExpense: String(localized: "收支分析")
        case .investments: String(localized: "投资")
        }
    }

    var detail: String {
        switch self {
        case .incomeExpense: String(localized: "收入、支出、现金流与分类洞察")
        case .investments: String(localized: "持仓市值、成本与收益")
        }
    }

    var systemImage: String {
        switch self {
        case .incomeExpense: "chart.bar.xaxis"
        case .investments: "chart.pie"
        }
    }

    var resourceKind: LedgerAnalysisResourceKind {
        switch self {
        case .incomeExpense: .incomeExpense
        case .investments: .investments
        }
    }
}

struct LedgerAnalysisView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let kind: LedgerAnalysisKind
    var isRoot = false

    @State private var resource: LedgerAnalysisResource?
    @State private var errorMessage: String?
    @State private var reloadToken = 0
    @State private var loadedKey: AnalysisRequestKey?
    /// 投资's holdings print in the currency they are priced in.
    @AppStorage("ledger.investments.native-currency") private var investmentsInNativeCurrency = false
    // Above the cached/loaded branches, which rebuild the report on every reload.
    @State private var chartReveals = LedgerChartRevealMemory()

    private var requestKey: AnalysisRequestKey {
        // 投资 is about today, in a currency of its own; the period is not its.
        let investments = kind == .investments
        return AnalysisRequestKey(
            kind: kind,
            start: investments ? "" : session.selectedRange.start,
            end: investments ? LedgerDateRange.today(now: session.now) : session.selectedRange.end,
            valuationCurrency: investments ? session.investmentCurrency : session.ledger?.valuationCurrency ?? "CNY",
            presentationID: session.analysisPresentationID,
            revision: session.localTransactionPresentationRevision,
            reloadToken: reloadToken
        )
    }

    /// 投资 stays on screen while it is added up in another currency.
    private var staleInvestments: LedgerAnalysisResource? {
        guard kind == .investments, let resource, let loadedKey,
              loadedKey.presentationID == requestKey.presentationID, errorMessage == nil,
              session.phase == .ready, !session.privacyShielded else { return nil }
        return resource
    }

    /// What the page shows. One branch for all of it, so the page keeps its
    /// place while a newer reading takes over.
    private var shown: (resource: LedgerAnalysisResource, stale: Bool)? {
        if let resource, loadedKey == requestKey, session.phase == .ready, !session.privacyShielded { return (resource, false) }
        if let cached = session.cachedAnalysisResource(kind.resourceKind) { return (cached, false) }
        return staleInvestments.map { ($0, true) }
    }

    private var portfolio: LedgerPortfolio? {
        guard session.phase == .ready, !session.privacyShielded,
              case let .investments(data)? = session.cachedAnalysisResource(.investments) ?? staleInvestments else { return nil }
        return data
    }

    private var investmentActions: AnyView? {
        guard kind == .investments else { return nil }
        return AnyView(InvestmentCurrencyMenu(portfolio: portfolio, showsNative: $investmentsInNativeCurrency))
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let shown {
                    content(shown.resource)
                        .opacity(shown.stale ? 0.45 : 1)
                        .allowsHitTesting(!shown.stale)
                } else if let errorMessage {
                    VStack(spacing: LedgerSpacing.lg) {
                        EmptyLedgerState(icon: "exclamationmark.triangle", title: String(localized: "分析数据加载失败"), detail: errorMessage)
                        Button("重新加载") { reloadToken += 1 }
                            .font(.system(size: LedgerType.body, weight: .semibold))
                            .foregroundStyle(BalancedPalette.onFill)
                            .padding(.horizontal, LedgerSpacing.xl)
                            .frame(minHeight: 44)
                            .background(BalancedPalette.fill)
                            .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
                            .buttonStyle(PressScaleButtonStyle())
                    }
                } else {
                    LedgerLoadingView(title: String(localized: "正在整理\(kind.title)数据"), layout: .page)
                }
            }
            .environment(\.ledgerChartRevealMemory, chartReveals)
        }
        .background(BalancedPalette.page)
        // Reports set their sections in two columns and holdings as a table
        // (TerminalAnalysisViews.swift), so they take the wide column.
        .terminalPageChrome(kind.title, isRoot: isRoot, showsTimeRange: kind != .investments,
                            actions: investmentActions,
                            readableWidth: LedgerWideLayout.analysisContentWidth)
        .task(id: requestKey) {
            await load(replacingContent: resource == nil)
        }
    }

    @ViewBuilder
    private func content(_ resource: LedgerAnalysisResource) -> some View {
        Group {
            switch resource {
            case let .incomeExpense(data):
                ScrollView {
                    TerminalIncomeExpenseReport(data: data)
                        .padding(.horizontal, horizontalSizeClass == .regular ? 0 : 20)
                        .padding(.bottom, 24)
                        .ledgerAdaptivePageWidth()
                }
                .accessibilityIdentifier("analysis-content-\(kind.rawValue)")
                .refreshable { await refresh() }
            case let .investments(data):
                InvestmentsReport(data: data, showsNative: investmentsInNativeCurrency, refresh: refresh)
            }
        }
        .ledgerToast($errorMessage)
        .id(kind)
    }

    private func load(replacingContent: Bool = true) async {
        let key = requestKey
        if replacingContent { resource = nil }
        errorMessage = nil
        do {
            let updated = try await session.analysisResource(kind.resourceKind)
            guard !Task.isCancelled, key == requestKey else { return }
            resource = updated
            loadedKey = key
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, key == requestKey else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func refresh() async {
        let key = requestKey
        do {
            let updated = try await session.analysisResource(kind.resourceKind, forceRefresh: true)
            guard !Task.isCancelled, key == requestKey else { return }
            resource = updated
            loadedKey = key
            errorMessage = nil
        } catch is CancellationError { } catch {
            guard !Task.isCancelled, key == requestKey else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct AnalysisRequestKey: Hashable {
    let kind: LedgerAnalysisKind
    let start: String
    let end: String
    let valuationCurrency: String
    let presentationID: Int
    let revision: UUID?
    let reloadToken: Int
}
