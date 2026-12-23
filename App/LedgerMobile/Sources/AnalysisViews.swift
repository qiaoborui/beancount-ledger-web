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
    // Above the cached/loaded branches, which rebuild the report on every reload.
    @State private var chartReveals = LedgerChartRevealMemory()

    private var requestKey: AnalysisRequestKey {
        AnalysisRequestKey(
            kind: kind,
            start: session.selectedRange.start,
            end: session.selectedRange.end,
            valuationCurrency: session.ledger?.valuationCurrency ?? "CNY",
            presentationID: session.analysisPresentationID,
            revision: session.localTransactionPresentationRevision,
            reloadToken: reloadToken
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let resource, loadedKey == requestKey, session.phase == .ready, !session.privacyShielded {
                    content(resource)
                } else if let cached = session.cachedAnalysisResource(kind.resourceKind) {
                    content(cached)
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
                    VStack(spacing: LedgerSpacing.md) {
                        ProgressView().tint(BalancedPalette.fill)
                        Text("正在整理\(kind.title)数据")
                            .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                            .foregroundStyle(BalancedPalette.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .environment(\.ledgerChartRevealMemory, chartReveals)
        }
        .background(BalancedPalette.page)
        // Reports set their sections in two columns and holdings as a table
        // (TerminalAnalysisViews.swift), so they take the wide column.
        .terminalPageChrome(kind.title, isRoot: isRoot, showsTimeRange: true,
                            readableWidth: LedgerWideLayout.analysisContentWidth)
        .task(id: requestKey) {
            await load(replacingContent: resource == nil)
        }
    }

    @ViewBuilder
    private func content(_ resource: LedgerAnalysisResource) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: LedgerSpacing.lg) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }
                }

                switch resource {
                case let .incomeExpense(data):
                    TerminalIncomeExpenseReport(data: data)
                case let .investments(data):
                    TerminalInvestmentsReport(data: data)
                }
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 0 : 20)
            .padding(.top, 0)
            .padding(.bottom, 24)
            .ledgerAdaptivePageWidth()
        }
        .id(kind)
        .accessibilityIdentifier("analysis-content-\(kind.rawValue)")
        .refreshable { await refresh() }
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
