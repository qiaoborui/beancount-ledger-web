import SwiftUI
import UIKit

/// 更多 › 附件: every document by month or by account.
struct LedgerDocumentsView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Mode: String, CaseIterable {
        case time, account
        var title: String { self == .time ? String(localized: "按时间") : String(localized: "按账户") }
    }

    @State private var snapshot: LedgerDocumentsSnapshot?
    @State private var errorMessage: String?
    @State private var mode = Mode.time
    @State private var kind: LedgerDocumentKind?
    @State private var searching = false
    @State private var query = ""
    @State private var adding: LedgerDocumentOrigin?
    @State private var opened: LedgerDocument?
    @State private var folder: String?
    @State private var attending = false

    private var writable: Bool { !session.isReadOnlyLedger }
    private var labels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    var body: some View {
        LedgerUIFormPage(style: .page, identifier: "documents-list", refresh: { await load() },
                         sections: [LedgerUIFormSection(id: "documents", items: items)], host: { id in AnyView(hosted(id)) })
        .ledgerToast(snapshot == nil ? nil : errorMessage) { errorMessage = nil }
        .background(BalancedPalette.page.ignoresSafeArea())
        .terminalPageChrome(String(localized: "附件"), isRoot: false, showsSync: false, actions: AnyView(actions))
        .task(id: LedgerDocumentLoadKey(session)) { await load() }
        .sheet(item: $adding, onDismiss: { Task { await load() } }) { origin in
            LedgerDocumentAddSheet(origin: origin).ledgerPrivacyProtectedSheet()
        }
        .modifier(LedgerDocumentPush(value: $opened) { LedgerDocumentDetailView(document: $0) })
        .modifier(LedgerDocumentPush(value: $folder) { LedgerDocumentAccountView(account: $0) })
        .navigationDestination(isPresented: $attending) { LedgerDocumentAttentionView() }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Button {
                searching.toggle()
                query = ""
            } label: { icon("magnifyingglass") }
                .disabled(snapshot?.documents.isEmpty != false)
                .accessibilityLabel(searching ? "关闭搜索" : "搜索附件")
                .accessibilityIdentifier("documents-search-toggle")
            if writable {
                LedgerDocumentOriginMenu { adding = $0 } label: { icon("plus") }
                    .disabled(snapshot == nil)
                    .accessibilityLabel("添加附件")
                    .accessibilityIdentifier("documents-add")
            }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16)).frame(width: 44, height: 44)
            .foregroundStyle(BalancedPalette.ink)
            .contentShape(Rectangle())
    }

    private var items: [LedgerUIFormItem] {
        guard let snapshot, !session.privacyShielded else { return [.hosted(id: errorMessage == nil ? "loading" : "error")] }
        guard !snapshot.documents.isEmpty || !snapshot.unregistered.isEmpty else {
            return [.content(id: "empty", LedgerUIDocumentNothing(
                id: "documents-empty", emblem: .sheet, title: String(localized: "还没有附件"),
                detail: String(localized: "把发票、合同和账单存进账本，并挂到对应的账户或交易上。"),
                add: writable ? LedgerUIFormAction { adding = $0 } : nil))]
        }
        return content(snapshot)
    }

    /// The states of reading the documents.
    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "error" {
            EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage ?? "",
                                  action: String(localized: "重试")) { Task { await load() } }
                .accessibilityIdentifier("documents-error")
        } else {
            LedgerLoadingView(title: String(localized: "正在读取附件"))
        }
    }

    private func content(_ snapshot: LedgerDocumentsSnapshot) -> [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = []
        if searching {
            items.append(.content(id: "search", LedgerUIEventSearch(
                identifier: "documents-search", placeholder: String(localized: "搜索名称、账户、标签或交易"), text: query, height: 40,
                inset: LedgerSpace.medium, side: LedgerSpace.page, clears: true, change: LedgerUIFormAction { query = $0 })))
        }
        items.append(.content(id: "modes", LedgerUIDocumentModes(
            titles: Mode.allCases.map(\.title), identifiers: Mode.allCases.map { "documents-mode-" + $0.rawValue },
            chosen: mode == .time ? 0 : 1, choose: LedgerUIFormAction { mode = Mode.allCases[$0] })))
        let counts = LedgerDocumentPresentation.kindCounts(snapshot.documents)
        if mode == .time, counts.count > 1 {
            let kinds: [LedgerDocumentKind?] = [nil] + counts.map { Optional($0.kind) }
            items.append(.content(id: "kinds", LedgerUIDocumentKinds(
                kinds: [LedgerUIDocumentKinds.Kind(id: "all", title: String(localized: "全部") + " \(snapshot.documents.count)")]
                    + counts.map { LedgerUIDocumentKinds.Kind(id: $0.kind.rawValue, title: "\($0.kind.title) \($0.count)") },
                chosen: kinds.firstIndex(of: kind) ?? 0, choose: LedgerUIFormAction { kind = kinds[$0] })))
        }
        if snapshot.attentionCount > 0, query.isEmpty {
            items.append(.content(id: "attention", LedgerUIDocumentAttention(
                title: String(localized: "\(snapshot.attentionCount) 份附件要处理"), detail: LedgerDocumentPresentation.attentionDetail(snapshot),
                top: mode == .time ? LedgerSpace.small : LedgerSpace.card, tap: LedgerUIFormAction { attending = true })))
        }
        let shown = LedgerDocumentPresentation.filtered(snapshot.documents, kind: mode == .time ? kind : nil,
                                                        query: query, labels: labels)
        if shown.isEmpty, !snapshot.documents.isEmpty {
            items.append(.content(id: "no-match", LedgerUIDocumentNothing(id: "documents-no-match", title: String(localized: "没有符合的附件"))))
        } else if mode == .time {
            items += LedgerDocumentMonth.items(shown, in: session, large: dynamicTypeSize.isAccessibilitySize) { opened = $0 }
        } else {
            for group in LedgerDocumentPresentation.folderGroups(shown) { items += folders(group) }
        }
        return items
    }

    private func folders(_ group: LedgerDocumentFolderGroup) -> [LedgerUIFormItem] {
        let today = LedgerDateRange.today(now: session.now)
        let labels = labels
        return [
            .content(id: "group-" + group.kind.rawValue, LedgerUIDocumentHeading(
                title: group.title, trailing: String(localized: "\(group.count) 份"), bottom: LedgerSpace.medium)),
            .content(id: "folders-" + group.kind.rawValue, LedgerUIDocumentFolders(
                folders: group.folders.map { folder in
                    let latest = LedgerDocumentPresentation.shortDate(folder.documents.first?.date ?? "", today: today)
                    return LedgerUIDocumentFolders.Folder(
                        account: folder.account, title: LedgerDocumentPresentation.accountLabel(folder.account, labels: labels),
                        detail: String(localized: "\(folder.documents.count) 份 · 最近 \(latest)"),
                        papers: folder.documents.prefix(3).map { LedgerUIDocumentPaper(.init($0), in: session) })
                },
                large: dynamicTypeSize.isAccessibilitySize, open: LedgerUIFormAction { folder = $0 })),
        ]
    }

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            let loaded = try await session.documents()
            snapshot = loaded
            errorMessage = nil
            if let ledgerID = session.localLedgerID {
                await LedgerDocumentThumbnailStore.shared.prune(ledgerID: ledgerID, keeping: loaded.files)
            }
            if let kind, !loaded.documents.contains(where: { $0.kind == kind }) { self.kind = nil }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// When a page of documents reads them again.
struct LedgerDocumentLoadKey: Equatable {
    let revision: UUID?
    let ready: Bool

    @MainActor init(_ session: LedgerSession) {
        revision = session.localTransactionPresentationRevision
        ready = session.phase == .ready && !session.privacyShielded
    }
}

/// Pushes a page for a value while there is one. A page of UIKit's has no
/// links of the stack it stands in.
struct LedgerDocumentPush<Value, Page: View>: ViewModifier {
    @Binding var value: Value?
    @ViewBuilder let page: (Value) -> Page

    func body(content: Content) -> some View {
        // Read here: a value only read in the closure would be an older one.
        let value = value
        content.navigationDestination(isPresented: Binding(get: { value != nil }, set: { if !$0 { self.value = nil } })) {
            if let value { page(value) }
        }
    }
}

extension LedgerDocumentMonth {
    /// Documents under their months, as a list's rows.
    @MainActor
    static func items(_ documents: [LedgerDocument], in session: LedgerSession, large: Bool,
                      open: @escaping (LedgerDocument) -> Void) -> [LedgerUIFormItem] {
        let today = LedgerDateRange.today(now: session.now)
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        return LedgerDocumentPresentation.months(documents).flatMap { month in
            [LedgerUIFormItem.content(id: "month-" + month.id, LedgerUIDocumentHeading(
                title: month.title(today: today), trailing: String(localized: "\(month.documents.count) 份")))]
                + month.documents.map { document in
                    LedgerUIFormItem.content(id: "document-" + document.id, LedgerUIDocumentRow(
                        document, in: session, labels: labels, today: today, ruled: document.id != month.documents.last?.id, large: large) {
                            open(document)
                        })
                }
        }
    }
}

extension LedgerUIDocumentRow {
    @MainActor
    init(_ document: LedgerDocument, in session: LedgerSession, labels: [String: String], today: String, side: CGFloat = LedgerSpace.page,
         ruled: Bool = false, large: Bool, open: @escaping () -> Void) {
        self.init(
            id: document.name, paper: LedgerUIDocumentPaper(.init(document), in: session),
            name: session.amountsVisible ? document.name : LedgerDocumentPresentation.hidingAmounts(document.name),
            detail: document.exists ? LedgerDocumentPresentation.detail(document, labels: labels) : String(localized: "找不到文件"),
            missing: !document.exists, date: LedgerDocumentPresentation.shortDate(document.date, today: today),
            spokenDate: LedgerDocumentPresentation.longDate(document.date), ruled: ruled, side: side, large: large,
            tap: LedgerUIFormAction { open() })
    }
}

/// One account's documents, opened from its card.
struct LedgerDocumentAccountView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let account: String
    @State private var documents: [LedgerDocument]?
    @State private var errorMessage: String?
    @State private var opened: LedgerDocument?

    private static var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "documents-account", sections: [LedgerUIFormSection(id: "documents", items: items)],
                         host: { id in AnyView(hosted(id)) })
        .background(BalancedPalette.page.ignoresSafeArea())
        .modifier(LedgerDocumentPush(value: $opened) { LedgerDocumentDetailView(document: $0) })
        .terminalPageChrome(LedgerDocumentPresentation.accountLabel(account,
            labels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])), isRoot: false, showsSync: false)
        .task(id: LedgerDocumentLoadKey(session)) { await load() }
    }

    private var items: [LedgerUIFormItem] {
        guard let documents, !session.privacyShielded else { return [.hosted(id: errorMessage == nil ? "loading" : "error")] }
        guard !documents.isEmpty else {
            return [.content(id: "empty", LedgerUIDocumentNothing(id: "documents-account-empty", title: String(localized: "这个账户没有附件了")))]
        }
        return LedgerDocumentMonth.items(documents, in: session, large: dynamicTypeSize.isAccessibilitySize) { opened = $0 }
    }

    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "error" {
            EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage ?? "",
                                  action: String(localized: "重试")) { Task { await load() } }
        } else {
            LedgerLoadingView(title: String(localized: "正在读取附件"))
        }
    }

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            documents = try await session.documents().documents.filter { $0.account == account }
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// To a document's page: a link, or a button where the caller opens it.
private struct LedgerDocumentLink<Label: View>: View {
    let document: LedgerDocument
    let open: (() -> Void)?
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let open {
            Button(action: open, label: label)
        } else {
            NavigationLink { LedgerDocumentDetailView(document: document) } label: { label() }
        }
    }
}

/// The 附件 section of an event or a transaction: a heading with the count,
/// thumbnails in a strip, and 添加. It takes the documents from its caller, so
/// a page reads the snapshot once.
struct LedgerDocumentStrip: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let documents: [LedgerDocument]
    /// What 添加 starts from (its tags, account, transaction); nil hides 添加.
    var draft: LedgerDocumentDraft?
    var onChange: () -> Void = {}
    /// Open and add for a page of UIKit's, which pushes and presents itself.
    var open: ((LedgerDocument) -> Void)?
    var add: ((LedgerDocumentOrigin) -> Void)?

    @State private var adding: LedgerDocumentOrigin?

    init(documents: [LedgerDocument], draft: LedgerDocumentDraft? = nil, open: ((LedgerDocument) -> Void)? = nil,
         add: ((LedgerDocumentOrigin) -> Void)? = nil, onChange: @escaping () -> Void = {}) {
        self.documents = documents
        self.draft = draft
        self.open = open
        self.add = add
        self.onChange = onChange
    }

    private func start(_ origin: LedgerDocumentOrigin) {
        if let add { add(origin) } else { adding = origin }
    }

    private var addable: Bool { draft != nil && !session.isReadOnlyLedger }

    var body: some View {
        if !documents.isEmpty || addable {
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                if documents.isEmpty {
                    emptyRow
                } else {
                    LedgerDocumentHeading(title: String(localized: "附件"), trailing: String(localized: "\(documents.count) 份"))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 140 : 80, maximum: 180),
                                                 spacing: LedgerSpace.small, alignment: .top)],
                              alignment: .leading, spacing: LedgerSpace.medium) {
                        ForEach(documents) { tile($0) }
                        if addable { addTile }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("documents-strip")
            .sheet(item: $adding) { origin in
                LedgerDocumentAddSheet(origin: origin, base: draft, onAdded: onChange).ledgerPrivacyProtectedSheet()
            }
        }
    }

    private func tile(_ document: LedgerDocument) -> some View {
        LedgerDocumentLink(document: document, open: open.map { open in { open(document) } }) {
            VStack(alignment: .leading, spacing: LedgerSpace.small) {
                LedgerDocumentThumbnail(source: .init(document), width: nil, height: 98, cornerRadius: 12)
                caption(session.amountsVisible ? document.name : LedgerDocumentPresentation.hidingAmounts(document.name),
                        document.exists ? document.kind.title : String(localized: "找不到文件"))
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documents-tile-\(document.name)")
    }

    private var addTile: some View {
        LedgerDocumentOriginMenu { start($0) } label: {
            VStack(alignment: .leading, spacing: LedgerSpace.small) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BalancedPalette.edge, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(height: 98)
                    .overlay { Image(systemName: "plus").font(.system(size: 17)).foregroundStyle(BalancedPalette.secondary) }
                    .contentShape(Rectangle())
                caption(String(localized: "添加"), String(localized: "拍照或选文件"))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加附件")
        .accessibilityIdentifier("documents-strip-add")
    }

    private func caption(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.ink).lineLimit(2)
            Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyRow: some View {
        LedgerDocumentOriginMenu { start($0) } label: {
            LedgerCard {
                LedgerCardRow(systemImage: "paperclip", title: String(localized: "添加附件"), detail: String(localized: "拍照或选文件")) {
                    Image(systemName: "plus").font(.system(size: 14)).foregroundStyle(BalancedPalette.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加附件")
        .accessibilityIdentifier("documents-strip-add")
    }
}
