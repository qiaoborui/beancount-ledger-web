#if os(iOS)
import SwiftUI

extension LedgerSession {
    /// A live artifact's page for the app's time range, its queries run
    /// against the open ledger; nil when no block is left to draw.
    func resolveLiveVisual(json: String) async -> LedgerAgentVisual? {
        let period = LedgerAgentLiveVisual.Period(range: selectedRange, now: now)
        let resolved = await LedgerAgentLiveVisual.resolve(json: json, period: period) { [weak self] query in
            guard let self else { throw LedgerAgentLiveVisual.LiveError(String(localized: "账本不可用")) }
            return try await self.runBQL(query: query)
        }
        guard var visual = LedgerAgentVisual(json: resolved) else { return nil }
        visual.title = nil
        return visual
    }
}

/// An artifact's native page. A live one runs its queries first, and again
/// when the time range or the ledger changes; a static one draws as written.
struct LedgerAgentArtifactNativePage: View {
    let spec: LedgerAgentArtifactSpec
    /// The session, read rather than observed, so a page on the overview is
    /// not drawn again for every change the session publishes.
    let session: LedgerSession
    /// What makes the queries run again: the range and the ledger's revision.
    let refreshKey: String
    var onAsk: (String) -> Void = { _ in }
    /// Told the page as drawn, for export.
    var onResolved: (LedgerAgentVisual) -> Void = { _ in }

    @State private var resolved: LedgerAgentVisual?
    @State private var failed = false

    var body: some View {
        Group {
            if !spec.isLive {
                LedgerAgentVisualView(visual: spec.visual, onAsk: onAsk)
            } else if let resolved {
                LedgerAgentVisualView(visual: resolved, onAsk: onAsk)
            } else if failed {
                Text("这个产物的数据没能读出来，试试让 Pilot 修一下。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityLabel("正在读取数据")
            }
        }
        .task(id: spec.isLive ? spec.json + "|" + refreshKey : "") {
            guard spec.isLive else {
                onResolved(spec.visual)
                return
            }
            let visual = await session.resolveLiveVisual(json: spec.json)
            guard !Task.isCancelled else { return }
            resolved = visual
            failed = visual == nil
            if let visual { onResolved(visual) }
        }
    }
}

extension LedgerSession {
    /// Opens Pilot on a new conversation asking `question`, the way a
    /// ledger://agent?q= link does.
    func askAgent(_ question: String) {
        var components = URLComponents()
        components.scheme = "ledger"
        components.host = "agent"
        components.queryItems = [URLQueryItem(name: "q", value: question)]
        if let url = components.url { openWidgetURL(url) }
    }

    /// What a live page reruns its queries for.
    var liveVisualRefreshKey: String {
        "\(selectedRange.start)|\(selectedRange.end)|\(overviewGeneration)"
    }
}
#endif
