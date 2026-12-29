import SwiftUI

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
    @FocusState private var searchFocused: Bool

    private var writable: Bool { !session.isReadOnlyLedger }
    private var labels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let snapshot, !session.privacyShielded {
                    if snapshot.documents.isEmpty, snapshot.unregistered.isEmpty { emptyState } else { content(snapshot) }
                } else if let errorMessage {
                    EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage,
                                          action: String(localized: "重试")) { Task { await load() } }
                        .accessibilityIdentifier("documents-error")
                } else {
                    LedgerLoadingView(title: String(localized: "正在读取附件"))
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, 6)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ledgerToast(snapshot == nil ? nil : errorMessage) { errorMessage = nil }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .accessibilityIdentifier("documents-list")
        .terminalPageChrome(String(localized: "附件"), isRoot: false, showsSync: false, actions: AnyView(actions))
        .task(id: LedgerDocumentLoadKey(session)) { await load() }
        .refreshable { await load() }
        .sheet(item: $adding, onDismiss: { Task { await load() } }) { origin in
            LedgerDocumentAddSheet(origin: origin).ledgerPrivacyProtectedSheet()
        }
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

    @ViewBuilder private func content(_ snapshot: LedgerDocumentsSnapshot) -> some View {
        if searching {
            LedgerAgentSearchField(prompt: "搜索名称、账户、标签或交易", text: $query, identifier: "documents-search")
                .focused($searchFocused)
                .onAppear { searchFocused = true }
                .padding(.bottom, LedgerSpace.medium)
        }
        modePicker
        if mode == .time { kindChips(snapshot.documents) }
        if snapshot.attentionCount > 0, query.isEmpty { attentionCard(snapshot) }

        let shown = LedgerDocumentPresentation.filtered(snapshot.documents, kind: mode == .time ? kind : nil,
                                                        query: query, labels: labels)
        if shown.isEmpty, !snapshot.documents.isEmpty {
            Text("没有符合的附件").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta)
                .frame(maxWidth: .infinity).padding(.top, 48)
                .accessibilityIdentifier("documents-no-match")
        } else if mode == .time {
            LedgerDocumentMonthList(documents: shown)
        } else {
            ForEach(LedgerDocumentPresentation.folderGroups(shown)) { folders($0) }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases, id: \.self) { option in
                let selected = option == mode
                Button { withLedgerAnimation(LedgerMotion.segment) { mode = option } } label: {
                    Text(option.title)
                        .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                        .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(selected ? BalancedPalette.mark : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("documents-mode-\(option.rawValue)")
            }
        }
        .padding(LedgerSpace.tight)
        .background(BalancedPalette.sunken, in: Capsule())
    }

    @ViewBuilder private func kindChips(_ documents: [LedgerDocument]) -> some View {
        let counts = LedgerDocumentPresentation.kindCounts(documents)
        if counts.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LedgerSpace.small) {
                    chip(String(localized: "全部"), count: documents.count, value: nil)
                    ForEach(counts, id: \.kind) { chip($0.kind.title, count: $0.count, value: $0.kind) }
                }
                .padding(.horizontal, LedgerSpace.page)
            }
            .padding(.horizontal, -LedgerSpace.page)
            .padding(.top, LedgerSpace.small)
        }
    }

    private func chip(_ title: String, count: Int, value: LedgerDocumentKind?) -> some View {
        let selected = kind == value
        return Button { withLedgerAnimation(LedgerMotion.segment) { kind = value } } label: {
            Text(verbatim: "\(title) \(count)").balancedFont(size: LedgerType.body).monospacedDigit()
                .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(selected ? BalancedPalette.mark : BalancedPalette.sunken, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("documents-kind-\(value?.rawValue ?? "all")")
    }

    private func attentionCard(_ snapshot: LedgerDocumentsSnapshot) -> some View {
        NavigationLink {
            LedgerDocumentAttentionView()
        } label: {
            HStack(spacing: LedgerSpace.card) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 16)).foregroundStyle(BalancedPalette.expense)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(snapshot.attentionCount) 份附件要处理").balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                    Text(LedgerDocumentPresentation.attentionDetail(snapshot)).balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                LedgerCardChevron()
            }
            .padding(.horizontal, LedgerSpace.card)
            .padding(.vertical, LedgerSpace.medium)
            .ledgerCardSurface(cornerRadius: LedgerRound.card)
            .contentShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
        .padding(.top, mode == .time ? LedgerSpace.small : LedgerSpace.card)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documents-attention")
    }

    private func folders(_ group: LedgerDocumentFolderGroup) -> some View {
        VStack(alignment: .leading, spacing: LedgerSpace.medium) {
            LedgerDocumentHeading(title: group.title, trailing: String(localized: "\(group.count) 份"))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 150),
                                         spacing: LedgerSpace.small, alignment: .top)], spacing: LedgerSpace.small) {
                ForEach(group.folders) { folder in
                    NavigationLink {
                        LedgerDocumentAccountView(account: folder.account)
                    } label: { LedgerDocumentFolderCard(folder: folder, label: LedgerDocumentPresentation.accountLabel(folder.account, labels: labels)) }
                        .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                        .accessibilityIdentifier("documents-folder-\(folder.account)")
                }
            }
        }
        .padding(.top, 28)
    }

    private var emptyState: some View {
        VStack(spacing: LedgerSpace.medium) {
            LedgerDocumentPlaceholder(kind: .pdf)
                .frame(width: 56, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(BalancedPalette.ruleStrong, lineWidth: 1))
            Text("还没有附件").balancedFont(size: LedgerType.title, weight: .medium).foregroundStyle(BalancedPalette.ink)
            Text("把发票、合同和账单存进账本，并挂到对应的账户或交易上。")
                .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta)
                .multilineTextAlignment(.center)
            if writable {
                LedgerDocumentOriginMenu { adding = $0 } label: {
                    LedgerDocumentPill(title: String(localized: "添加附件"), fill: BalancedPalette.sunken)
                }
                .accessibilityIdentifier("documents-empty-add")
            }
        }
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
        .padding(.top, 96)
        .accessibilityIdentifier("documents-empty")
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

/// Documents under their months.
struct LedgerDocumentMonthList: View {
    @EnvironmentObject private var session: LedgerSession
    let documents: [LedgerDocument]

    var body: some View {
        let today = LedgerDateRange.today(now: session.now)
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(LedgerDocumentPresentation.months(documents)) { month in
                LedgerDocumentHeading(title: month.title(today: today), trailing: String(localized: "\(month.documents.count) 份"))
                    .padding(.top, 28)
                    .padding(.bottom, LedgerSpace.tight)
                ForEach(month.documents) { document in
                    LedgerDocumentRow(document: document)
                        .overlay(alignment: .bottom) {
                            if document.id != month.documents.last?.id { BalancedPalette.rule.frame(height: 0.5) }
                        }
                }
            }
        }
    }
}

private struct LedgerDocumentFolderCard: View {
    @EnvironmentObject private var session: LedgerSession
    let folder: LedgerDocumentFolder
    let label: String

    var body: some View {
        let latest = LedgerDocumentPresentation.shortDate(folder.documents.first?.date ?? "",
                                                          today: LedgerDateRange.today(now: session.now))
        VStack(alignment: .leading, spacing: LedgerSpace.card) {
            ZStack(alignment: .bottomLeading) {
                ForEach(Array(folder.documents.prefix(3).enumerated()).reversed(), id: \.element.id) { index, document in
                    LedgerDocumentThumbnail(source: .init(document), width: 44, height: 56, cornerRadius: 8)
                        .rotationEffect(.degrees([0, 3, 7][index]))
                        .offset(x: CGFloat(index) * 17, y: [0, -4, -8][index])
                }
            }
            .padding(.top, LedgerSpace.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    .lineLimit(2)
                Text("\(folder.documents.count) 份 · 最近 \(latest)").balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta).monospacedDigit()
            }
            .multilineTextAlignment(.leading)
        }
        .padding(LedgerSpace.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerCardSurface(cornerRadius: LedgerRound.card)
        .contentShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// One account's documents, opened from its card.
struct LedgerDocumentAccountView: View {
    @EnvironmentObject private var session: LedgerSession
    let account: String
    @State private var documents: [LedgerDocument]?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            Group {
                if let documents, !session.privacyShielded {
                    if documents.isEmpty {
                        Text("这个账户没有附件了").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta)
                            .frame(maxWidth: .infinity).padding(.top, 48)
                    } else {
                        LedgerDocumentMonthList(documents: documents)
                    }
                } else if let errorMessage {
                    EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage,
                                          action: String(localized: "重试")) { Task { await load() } }
                } else {
                    LedgerLoadingView(title: String(localized: "正在读取附件"))
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, 24)
        }
        .background(BalancedPalette.page)
        .accessibilityIdentifier("documents-account")
        .terminalPageChrome(LedgerDocumentPresentation.accountLabel(account,
            labels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])), isRoot: false, showsSync: false)
        .task(id: LedgerDocumentLoadKey(session)) { await load() }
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

/// One document as a row: thumbnail, name, account and relation, date.
/// Tapping opens its page.
struct LedgerDocumentRow: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let document: LedgerDocument
    /// Opens it for a page of UIKit's, whose rows are outside the stack a link pushes on.
    var open: (() -> Void)?

    var body: some View {
        LedgerDocumentLink(document: document, open: open) {
            HStack(spacing: 14) {
                LedgerDocumentThumbnail(source: .init(document))
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.amountsVisible ? document.name : LedgerDocumentPresentation.hidingAmounts(document.name))
                            .balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                            .lineLimit(2)
                        Text(document.exists ? detail : String(localized: "找不到文件"))
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(document.exists ? BalancedPalette.meta : BalancedPalette.expense)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(LedgerDocumentPresentation.shortDate(document.date, today: LedgerDateRange.today(now: session.now)))
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).monospacedDigit()
                        .accessibilityLabel(LedgerDocumentPresentation.longDate(document.date))
                }
            }
            .padding(.vertical, LedgerSpace.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(LedgerCardPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documents-row-\(document.name)")
    }

    private var detail: String {
        LedgerDocumentPresentation.detail(document,
            labels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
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
