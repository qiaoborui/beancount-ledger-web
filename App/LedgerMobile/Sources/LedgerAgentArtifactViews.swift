#if os(iOS)
import SwiftUI
import UIKit

/// What 继续修改 does with an artifact: the chat page puts a request naming it
/// in the composer. Absent where there is no composer to fill.
struct LedgerAgentReviseArtifact: Sendable {
    let revise: @MainActor @Sendable (LedgerAgentArtifactSpec) -> Void
}

private struct LedgerAgentReviseArtifactKey: EnvironmentKey {
    static let defaultValue: LedgerAgentReviseArtifact? = nil
}

extension EnvironmentValues {
    var ledgerAgentReviseArtifact: LedgerAgentReviseArtifact? {
        get { self[LedgerAgentReviseArtifactKey.self] }
        set { self[LedgerAgentReviseArtifactKey.self] = newValue }
    }
}

extension LedgerAgentArtifactSpec {
    /// The request 继续修改 leaves in the composer, for the user to finish.
    var revisionPrompt: String {
        String(localized: "修改产物「\(title)」（id: \(id)）：")
    }
}

/// An artifact in a reply: a card with its title and summary that opens the
/// page full screen, at the version this reply wrote.
struct LedgerAgentArtifactCard: View {
    let artifact: LedgerAgentArtifactSpec
    var onAsk: (String) -> Void = { _ in }
    @Environment(\.ledgerAgentReviseArtifact) private var revise
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var presented = false

    var body: some View {
        LedgerUIFormContentHost(content: LedgerUIArtifactCard(
            id: "ledger-agent-artifact-card", title: artifact.title, detail: artifact.summary ?? String(localized: "产物 · 点开查看"),
            open: LedgerUIFormAction { presented = true }))
        .id(typeSize)
        .fullScreenCover(isPresented: $presented) {
            LedgerAgentArtifactScreen(artifact: artifact, onClose: { presented = false },
                                      onAsk: { question in
                                          presented = false
                                          onAsk(question)
                                      },
                                      onRevise: revise.map { revise in
                                          { (spec: LedgerAgentArtifactSpec) in
                                              presented = false
                                              revise.revise(spec)
                                          }
                                      })
                // A ledger:// link closes the page first, so the page it
                // opens is not hidden behind it.
                .environment(\.openURL, OpenURLAction { url in
                    presented = false
                    openURL(url)
                    return .handled
                })
                .ledgerPrivacyProtectedSheet()
        }
    }
}

/// An artifact the reply is still writing.
struct LedgerAgentArtifactBuildingCard: View {
    let title: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LedgerUIFormContentHost(content: LedgerUIArtifactCard(
            id: "ledger-agent-artifact-building", title: title ?? String(localized: "产物"), detail: String(localized: "正在生成…")))
            .id(typeSize)
            .ledgerPulse(low: 0.55)
    }
}

#if DEBUG
/// A redacted page still reads to VoiceOver: the UI test reads the redaction
/// the page is drawn with here instead.
private struct LedgerAgentArtifactRedactionProbe: View {
    @Environment(\.redactionReasons) private var reasons

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: reasons.isEmpty ? "drawn" : "privacy-redacted"))
            .accessibilityIdentifier("ledger-agent-artifact-redaction")
    }
}
#endif

/// One artifact full screen: the page, its versions, and 继续修改.
struct LedgerAgentArtifactScreen: View {
    /// What to show first: the version a reply wrote, or the latest.
    let artifact: LedgerAgentArtifactSpec
    var onClose: () -> Void
    var onAsk: (String) -> Void = { _ in }
    var onRevise: ((LedgerAgentArtifactSpec) -> Void)?
    /// Set from the 产物 list, which can delete.
    var onDelete: (() -> Void)?

    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var shelf = LedgerAgentArtifactShelf.shared
    @State private var record: LedgerAgentArtifactRecord?
    @State private var shown: LedgerAgentArtifactSpec?
    @State private var shownVersion: Int?
    @State private var confirmingDelete = false
    /// Bumped by 重新载入数据 so an HTML page runs its queries again.
    @State private var reload = 0
    @State private var webHandle = LedgerAgentArtifactWebHandle()
    @State private var exportDirectory = ShareImageDirectory()
    @State private var exporting: LedgerAgentArtifactExport.Format?
    @State private var shared: SharedFile?
    @State private var exportFailed = false
    /// A native page as last drawn, its live queries filled in, for export.
    @State private var drawn: LedgerAgentVisual?
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var current: LedgerAgentArtifactSpec { shown ?? artifact }

    /// Today on the device's calendar, as yyyy-MM-dd.
    private static var today: String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: current.title).balancedFont(size: LedgerType.title, weight: .semibold)
                .foregroundStyle(LedgerAgentPalette.ink)
                .accessibilityAddTraits(.isHeader)
            if let summary = current.summary {
                Text(verbatim: summary).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
            }
            if let caption = versionCaption {
                Text(verbatim: caption).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
            }
            if current.isLive {
                Label(LedgerAgentLiveVisual.followsPeriod(json: current.json)
                      ? String(localized: "实时数据 · 跟随时间范围（\(session.selectedRange.displayTitle)）")
                      : String(localized: "实时数据 · 每次打开重新查询"),
                      systemImage: "dot.radiowaves.left.and.right")
                    .balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                    .accessibilityIdentifier("ledger-agent-artifact-live")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let html = current.html {
                    // The page scrolls itself, under the heading.
                    VStack(alignment: .leading, spacing: 10) {
                        heading
                        LedgerAgentArtifactHTMLView(
                            html: html,
                            context: .init(title: current.title, today: Self.today,
                                           currency: session.ledger?.valuationCurrency ?? "CNY"),
                            reload: reload,
                            runQuery: { query in try await session.runBQL(query: query) },
                            onOpen: { url in openURL(url) },
                            onAsk: onAsk,
                            handle: webHandle)
                            .id(current.json)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            heading
                            LedgerAgentArtifactNativePage(spec: current, session: session,
                                                          refreshKey: session.liveVisualRefreshKey,
                                                          onAsk: onAsk, onResolved: { drawn = $0 })
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(LedgerAgentPalette.page)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onClose).accessibilityIdentifier("ledger-agent-artifact-close")
                }
                ToolbarItem(placement: .primaryAction) { menu }
                ToolbarItem(placement: .primaryAction) { shareMenu }
            }
            .privacySensitive()
        }
        #if DEBUG
        .overlay(alignment: .topLeading) { LedgerAgentArtifactRedactionProbe() }
        #endif
        .task(id: shelf.revision) { await load() }
        .sheet(item: $shared, onDismiss: discardExport) { file in
            LedgerAgentShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .alert("没能导出", isPresented: $exportFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("页面还没载入完，或者内容太长。稍后再试。")
        }
        // Locking removes the exported file, as other sharing does.
        .onChange(of: session.phase) { _, phase in
            if phase != .ready { shared = nil; discardExport() }
        }
        .onChange(of: session.privacyShielded) { _, shielded in
            if shielded { shared = nil; discardExport() }
        }
        .onDisappear(perform: discardExport)
        .confirmationDialog("删除这个产物？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { onDelete?() }
        } message: {
            Text("它的所有版本都会删掉，对话里的卡片仍然可以打开当时的版本。")
        }
    }

    private var versionCaption: String? {
        guard let record, let number = shownVersion ?? record.version(matching: current)?.number else { return nil }
        let date = (record.version(number)?.savedAt ?? record.updatedAt).formatted(date: .abbreviated, time: .shortened)
        if record.versions.count > 1 {
            return String(localized: "第 \(number) 版，共 \(record.versions.count) 版 · \(date)")
        }
        return date
    }

    private var menu: some View {
        Menu {
            if let onRevise {
                Button("继续修改", systemImage: "pencil") { onRevise(current) }
                    .accessibilityIdentifier("ledger-agent-artifact-revise")
                if !current.isHTML && !current.isLive {
                    Button("用最新数据刷新", systemImage: "arrow.clockwise") {
                        onAsk(String(localized: "用最新的账本数据刷新产物「\(current.title)」（id: \(current.id)），结构不变。"))
                    }
                }
            }
            if current.isHTML {
                // The page queries the ledger as it loads, so loading it
                // again is the refresh; no model call.
                Button("重新载入数据", systemImage: "arrow.clockwise") { reload += 1 }
            }
            if let record, record.versions.count > 1 {
                Menu("历史版本") {
                    ForEach(Array(record.versions.reversed()), id: \.number) { version in
                        Button {
                            if let spec = LedgerAgentArtifactSpec(json: version.spec) {
                                shown = spec
                                shownVersion = version.number
                            }
                        } label: {
                            Text("第 \(version.number) 版 · \(version.savedAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
            }
            // Only a saved native page can go on the overview, which reads it
            // back by id.
            if !current.isHTML, record != nil {
                pinButton
            }
            Button(current.isHTML ? "复制源码" : "复制 JSON", systemImage: "doc.on.doc") { UIPasteboard.general.string = current.json }
            if onDelete != nil {
                Button("删除", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("更多")
        .accessibilityIdentifier("ledger-agent-artifact-more")
    }

    /// 放到首页: the artifact as a block of the overview, after the others.
    @ViewBuilder
    private var pinButton: some View {
        let entry = OverviewEntry.artifact(current.id)
        if session.overviewEntries.contains(entry) {
            Button("从首页移除", systemImage: "pin.slash") {
                session.setOverviewEntries(session.overviewEntries.filter { $0 != entry })
            }
            .accessibilityIdentifier("ledger-agent-artifact-unpin")
        } else {
            Button("放到首页", systemImage: "pin") {
                LedgerFeedback.light()
                session.setOverviewEntries(session.overviewEntries + [entry])
            }
            .accessibilityIdentifier("ledger-agent-artifact-pin")
        }
    }

    private var shareMenu: some View {
        Menu {
            Button("分享长图", systemImage: "photo") { export(.image) }
                .accessibilityIdentifier("ledger-agent-artifact-share-image")
            Button("分享 PDF", systemImage: "doc.richtext") { export(.pdf) }
                .accessibilityIdentifier("ledger-agent-artifact-share-pdf")
        } label: {
            if exporting != nil {
                ProgressView()
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .disabled(exporting != nil || session.phase != .ready || session.privacyShielded)
        .accessibilityLabel("分享")
        .accessibilityIdentifier("ledger-agent-artifact-share")
    }

    private func export(_ format: LedgerAgentArtifactExport.Format) {
        guard exporting == nil else { return }
        exporting = format
        let spec = current
        let scheme = colorScheme
        Task { @MainActor in
            defer { exporting = nil }
            do {
                let pdf: Data
                if spec.isHTML {
                    guard let webView = webHandle.webView else { throw LedgerAgentArtifactExport.ExportError.empty }
                    pdf = try await LedgerAgentArtifactExport.pdf(web: webView, heading: heading, scheme: scheme)
                } else {
                    pdf = try LedgerAgentArtifactExport.pdf(
                        native: VStack(alignment: .leading, spacing: 10) {
                            heading
                            LedgerAgentVisualView(visual: drawn ?? spec.visual)
                        },
                        scheme: scheme)
                }
                let data = format == .pdf ? pdf : try LedgerAgentArtifactExport.png(fromPDF: pdf, scheme: scheme)
                // The ledger may have locked while the file was drawn.
                guard session.phase == .ready, !session.privacyShielded else { return }
                let url = try exportDirectory.write(
                    data, fileName: LedgerAgentArtifactExport.fileName(title: spec.title, format: format))
                shared = SharedFile(url: url)
            } catch {
                exportFailed = true
            }
        }
    }

    private func discardExport() {
        guard shared == nil else { return }
        exportDirectory.discard()
    }

    private func load() async {
        guard let repository = session.localRepository,
              let data = await repository.workspace.agentArtifact(id: artifact.id) else { return }
        record = LedgerAgentArtifactRecord.decode(data)
    }
}

extension LedgerAgentArtifactRecord {
    /// The saved version whose block is this one.
    func version(matching spec: LedgerAgentArtifactSpec) -> Version? {
        versions.last { $0.spec == spec.json }
    }
}

/// Every artifact of this ledger, newest first, from the history drawer.
struct LedgerAgentArtifactsView: View {
    /// Leaves a request in the chat's composer and returns to it.
    var onRevise: (LedgerAgentArtifactSpec) -> Void
    var onAsk: (String) -> Void
    /// The composer at the bottom: a request for a new artifact, sent in a
    /// conversation of its own.
    var onCreate: ((String) -> Void)? = nil
    /// The round button at the top left: back to the conversations drawer.
    /// Without it the page has a back chevron there instead.
    var onMenu: (() -> Void)? = nil

    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var shelf = LedgerAgentArtifactShelf.shared
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Item] = []
    @State private var loaded = false
    @State private var opened: Opened?
    @State private var searching = false
    @State private var query = ""
    @State private var byName = false
    @State private var draft = ""
    @FocusState private var writing: Bool

    private struct Opened: Identifiable {
        let spec: LedgerAgentArtifactSpec
        var id: String { spec.id }
    }

    /// A record with its latest page read once, to open it and to revise it.
    private struct Item: Identifiable {
        let record: LedgerAgentArtifactRecord
        let spec: LedgerAgentArtifactSpec?
        var id: String { record.id }

        /// 3 天前 · 第 2 版 · 实时数据, the parts that exist.
        var detail: String {
            var parts = [LedgerAgentArtifactAge.text(record.updatedAt)]
            let versions = record.versions.count
            if versions > 1 { parts.append(String(localized: "第 \(versions) 版")) }
            if spec?.isLive == true { parts.append(String(localized: "实时数据")) }
            return parts.joined(separator: " · ")
        }
    }

    private var shown: [Item] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = words.isEmpty ? items : items.filter {
            $0.record.title.localizedCaseInsensitiveContains(words)
                || ($0.record.summary?.localizedCaseInsensitiveContains(words) ?? false)
        }
        return byName ? matching.sorted { $0.record.title.localizedStandardCompare($1.record.title) == .orderedAscending } : matching
    }

    var body: some View {
        LedgerUICardFormPage(bottom: 16, parts: parts)
        .toolbar(.hidden, for: .navigationBar)
        .ledgerSoftTopEdge()
        .ledgerGlassTopBar { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        .background { TerminalBackGestureBridge().frame(width: 0, height: 0) }
        .privacySensitive()
        .task(id: shelf.revision) { await load() }
        .fullScreenCover(item: $opened) { item in
            LedgerAgentArtifactScreen(artifact: item.spec, onClose: { opened = nil },
                                      onAsk: { question in
                                          opened = nil
                                          onAsk(question)
                                      },
                                      onRevise: { spec in
                                          opened = nil
                                          onRevise(spec)
                                      },
                                      onDelete: {
                                          opened = nil
                                          delete(item.spec.id)
                                      })
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme?.lowercased() == "ledger" else { return .systemAction }
                    opened = nil
                    session.openWidgetURL(url)
                    return .handled
                })
                .ledgerPrivacyProtectedSheet()
        }
    }

    // MARK: Bars

    /// Claude's 产物 bar: a round button at the leading edge, a capsule with
    /// search and more at the trailing one, no title (the page sets it large).
    private var topBar: some View {
        HStack(spacing: 8) {
            if let onMenu {
                roundButton("sidebar.left", label: "历史对话", identifier: "ledger-agent-artifacts-menu", action: onMenu)
            } else {
                roundButton("chevron.left", label: "返回上一页", identifier: "ledger-agent-artifacts-back") { dismiss() }
            }
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                barIcon("magnifyingglass", label: searching ? "收起搜索" : "搜索产物", identifier: "ledger-agent-artifacts-search") {
                    withLedgerAnimation(LedgerMotion.soft) {
                        searching.toggle()
                        if !searching { query = "" }
                    }
                    writing = false
                }
                moreMenu
            }
            .padding(.horizontal, 2)
            .background {
                if !LedgerGlass.isAvailable { Capsule().fill(LedgerAgentPalette.sunken) }
            }
            .ledgerGlassControl()
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private func roundButton(_ symbol: String, label: LocalizedStringKey, identifier: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 44, height: 44)
                .background {
                    if !LedgerGlass.isAvailable { Circle().fill(LedgerAgentPalette.sunken) }
                }
                .ledgerGlassControl()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func barIcon(_ symbol: String, label: LocalizedStringKey, identifier: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var moreMenu: some View {
        Menu {
            Picker("排序", selection: $byName) {
                Label("最近更新", systemImage: "clock").tag(false)
                Label("按名称", systemImage: "textformat").tag(true)
            }
            if onCreate != nil {
                Button { writing = true } label: { Label("新建产物", systemImage: "plus") }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
        .accessibilityIdentifier("ledger-agent-artifacts-more")
    }

    // MARK: The list

    private var parts: [LedgerUICardPart] {
        let shown = self.shown
        var parts: [LedgerUICardPart] = [.content(id: "title", LedgerUIArtifactTitle(text: String(localized: "产物"), tight: searching))]
        if searching {
            parts.append(.content(id: "search", LedgerUIArtifactSearch(text: query, write: LedgerUIFormAction { query = $0 }), gap: 12))
        }
        if loaded && items.isEmpty {
            parts.append(.content(id: "none", LedgerUIArtifactEmpty(
                title: String(localized: "还没有产物"),
                text: String(localized: "让 Pilot「做一个 2026 年餐饮支出面板」「生成一份本月账单报告」，做好的页面会存在这里，随时打开、继续修改或用最新数据刷新。")), gap: 12))
        } else if loaded && shown.isEmpty {
            parts.append(.content(id: "unfound", LedgerUIFormWords(
                text: String(localized: "没有找到相关的产物"), insets: NSDirectionalEdgeInsets(top: 40, leading: 0, bottom: 0, trailing: 0), centered: true), gap: 12))
        }
        return parts + shown.map { item in
            .content(id: "artifact-" + item.id, LedgerUIArtifactRow(
                title: item.record.title, summary: item.record.summary.flatMap { $0.isEmpty ? nil : $0 }, detail: item.detail,
                open: LedgerUIFormAction { open(item) },
                revise: item.spec.map { spec in LedgerUIFormAction { onRevise(spec) } },
                delete: LedgerUIFormAction { delete(item.id) }), gap: 12)
        }
    }

    /// The composer; the shell's tab bar lies under it.
    private var bottom: some View {
        VStack(spacing: 0) {
            if onCreate != nil { composer }
        }
        .padding(.top, 10)
        .ledgerIconTabBarGround()
    }

    private var composer: some View {
        let ready = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("做一个文档、报表或应用", text: $draft, axis: .vertical)
                .balancedFont(size: LedgerType.body)
                .lineLimit(1...5)
                .focused($writing)
                .padding(.vertical, 11)
                .padding(.leading, 18)
                .accessibilityIdentifier("ledger-agent-artifacts-composer")
            Button(action: create) {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LedgerAgentPalette.page)
                    .frame(width: 32, height: 32)
                    .background(LedgerAgentPalette.ink.opacity(ready ? 1 : 0.25), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .padding(.trailing, 6)
            .padding(.bottom, 6)
            .accessibilityLabel("发送")
            .accessibilityIdentifier("ledger-agent-artifacts-send")
        }
        .frame(minHeight: 44)
        .background {
            if !LedgerGlass.isAvailable {
                RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).fill(LedgerAgentPalette.sunken)
            }
        }
        .modifier(LedgerAgentArtifactComposerGlass())
        .padding(.horizontal, 12)
        .padding(.bottom, writing ? 8 : 4)
    }

    // MARK: Actions

    private func create() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let onCreate else { return }
        draft = ""
        writing = false
        onCreate(String(localized: "做一个产物：\(text)"))
    }

    private func open(_ item: Item) {
        if let spec = item.spec { opened = Opened(spec: spec) }
    }

    private func load() async {
        guard let repository = session.localRepository else { return }
        let data = await repository.workspace.agentArtifacts()
        items = data.compactMap(LedgerAgentArtifactRecord.decode)
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { record in Item(record: record, spec: record.latest.flatMap { LedgerAgentArtifactSpec(json: $0.spec) }) }
        loaded = true
    }

    private func delete(_ id: String) {
        guard let repository = session.localRepository else { return }
        withLedgerAnimation(LedgerMotion.soft) { items.removeAll { $0.id == id } }
        Task {
            await repository.workspace.removeAgentArtifact(id: id)
            LedgerAgentCloudSync.shared.localChanged()
            LedgerAgentArtifactShelf.shared.changed()
        }
    }
}

/// The composer's ground: glass on iOS 26, rounded to a capsule at one line.
private struct LedgerAgentArtifactComposerGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        } else {
            content
        }
    }
}

/// How long ago an artifact changed, short as Claude writes it (2d, 3h).
enum LedgerAgentArtifactAge {
    static func text(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return String(localized: "刚刚")
        case ..<3600: return String(localized: "\(Int(seconds / 60)) 分钟前")
        case ..<86400: return String(localized: "\(Int(seconds / 3600)) 小时前")
        case ..<(86400 * 30): return String(localized: "\(Int(seconds / 86400)) 天前")
        default: return date.formatted(.dateTime.year().month().day())
        }
    }
}
#endif
