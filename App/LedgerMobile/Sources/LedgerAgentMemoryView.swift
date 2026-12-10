#if os(iOS)
import SwiftUI

/// The ledger's memory folder, as the user reads and edits it: MEMORY.md,
/// which every conversation carries, and the topic files the assistant
/// reads when they matter. The assistant keeps them up to date on its own;
/// this page is where the user corrects, reorganises or clears them.
struct LedgerAgentMemoryView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @ObservedObject private var memorySync = LedgerAgentMemorySync.shared
    @ObservedObject private var sessions = LedgerAgentSessions.shared
    @Environment(\.dismiss) private var dismiss
    @State private var files: [String: String] = [:]
    @State private var updated: [String: Date] = [:]
    @State private var request = ""
    @FocusState private var requesting: Bool
    @State private var loaded = false
    @State private var error: String?
    @State private var confirmingClear = false
    @State private var creating = false
    @State private var query = ""

    private var topics: [String] {
        files.keys.filter { $0 != LedgerAgentMemoryLayout.indexName }.sorted()
    }

    private var shownTopics: [String] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return topics }
        return topics.filter {
            $0.localizedCaseInsensitiveContains(words)
                || LedgerAgentMemoryLayout.description(of: files[$0] ?? "").localizedCaseInsensitiveContains(words)
        }
    }

    private var indexBytes: Int { files[LedgerAgentMemoryLayout.indexName]?.utf8.count ?? 0 }
    private var totalBytes: Int { files.values.reduce(0) { $0 + $1.utf8.count } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let error {
                    StatusBanner(message: error) { self.error = nil }.padding(.bottom, 12)
                }
                switchCard
                indexSection
                topicsSection
                if memorySync.available { cloudSection }
                if !files.isEmpty {
                    Button(role: .destructive) { confirmingClear = true } label: {
                        Text("清空记忆")
                            .balancedFont(size: 15, weight: .medium)
                            .foregroundStyle(BalancedPalette.expense)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 20)
                    .accessibilityIdentifier("ledger-agent-memory-clear")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .terminalNativeChrome()
        .ledgerSubpageChrome(String(localized: "记忆"))
        .privacySensitive()
        .confirmationDialog("清空记忆？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { clear() }
        } message: {
            Text("助手会忘掉记下的所有偏好和习惯，之后再从对话里重新学。同步后其他设备和云端也会清空。")
        }
        .sheet(isPresented: $creating) {
            NavigationStack { LedgerAgentMemoryNewFileView(existing: Set(files.keys), onCreate: reload) }
                .environmentObject(session)
        }
        .safeAreaInset(edge: .bottom) { requestBar }
        .task { await load() }
        .task { await memorySync.syncNow() }
        .onChange(of: memorySync.revision) { _, _ in Task { await load() } }
    }

    // MARK: Sections

    /// 使用记忆, with how much the assistant holds.
    private var switchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LedgerAgentRowTile(systemImage: "brain", dimmed: !settings.usesMemory, onWell: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("使用记忆").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text(files.isEmpty
                         ? String(localized: "还没有记下任何东西")
                         : String(localized: "\(files.count) 个文件 · 共 \(LedgerAgentBytes.text(totalBytes))"))
                        .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                }
                Spacer(minLength: 8)
                Toggle("使用记忆", isOn: Binding(get: { settings.usesMemory }, set: { settings.setUsesMemory($0) }))
                    .labelsHidden()
                    .tint(BalancedPalette.ink)
                    .accessibilityIdentifier("ledger-agent-uses-memory")
            }
            Text(settings.usesMemory
                 ? String(localized: "助手会在对话里自己记下偏好和习惯，下次直接照做。")
                 : String(localized: "关掉后助手不读也不更新记忆，下面的内容仍然保留。"))
                .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                .lineSpacing(2)
        }
        .padding(14)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// MEMORY.md: what every conversation carries, with its first lines and
    /// how much of its room is used.
    private var indexSection: some View {
        let name = LedgerAgentMemoryLayout.indexName
        let preview = Self.preview(of: files[name] ?? "")
        return VStack(alignment: .leading, spacing: 0) {
            BalancedSectionLabel(text: String(localized: "总览"), aside: String(localized: "每次对话都会带上"))
                .padding(.top, 20).padding(.bottom, 6)
            NavigationLink {
                LedgerAgentMemoryFileView(path: name, onChange: reload)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(verbatim: name).balancedMono(size: 13, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        Spacer(minLength: 8)
                        if let date = updated[name] {
                            Text(LedgerAgentArtifactAge.text(date))
                                .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(BalancedPalette.edge).accessibilityHidden(true)
                    }
                    if preview.isEmpty {
                        if loaded {
                            Text("还没有记忆。和助手说「记住……」，或者点进来直接写。")
                                .balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
                                .multilineTextAlignment(.leading)
                        }
                    } else {
                        Text(verbatim: preview)
                            .balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                            .lineSpacing(3).lineLimit(4)
                            .multilineTextAlignment(.leading)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        LedgerAgentGauge(fraction: Double(indexBytes) / Double(LedgerAgentMemoryLayout.maxIndexBytes))
                        Text("\(LedgerAgentBytes.text(indexBytes)) / \(LedgerAgentBytes.text(LedgerAgentMemoryLayout.maxIndexBytes))")
                            .balancedFont(size: 11.5).foregroundStyle(BalancedPalette.meta)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ledger-agent-memory-index")
            Text("只放每次都用得上的规则；超过约 3 KB 时助手会把成块的细节挪进下面的记忆文件。")
                .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                .lineSpacing(2).padding(.top, 8).padding(.horizontal, 2)
        }
    }

    private var topicsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                BalancedSectionLabel(text: String(localized: "记忆文件"),
                                     aside: topics.isEmpty ? nil : "\(topics.count)")
                Spacer(minLength: 0)
                Button { creating = true } label: {
                    Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(width: 44, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -12)
                .accessibilityLabel("新建记忆文件")
                .accessibilityIdentifier("ledger-agent-memory-new")
            }
            .padding(.top, 12)
            if topics.count > 6 {
                LedgerAgentSearchField(prompt: "搜索记忆文件", text: $query, identifier: "ledger-agent-memory-query")
                    .padding(.vertical, 6)
            }
            if topics.isEmpty {
                Text("助手先看每个文件开头的说明，和问题有关才读全文。还没有的话，和助手聊聊「我的信用卡几号还款」，它会自己建。")
                    .balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
                    .lineSpacing(3)
                    .padding(.vertical, 8)
            } else if shownTopics.isEmpty {
                Text("没有找到相关的记忆文件")
                    .balancedFont(size: 14).foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shownTopics.enumerated()), id: \.element) { index, path in
                        NavigationLink {
                            LedgerAgentMemoryFileView(path: path, onChange: reload)
                        } label: {
                            topicRow(path)
                        }
                        .buttonStyle(.plain)
                        .ledgerAgentRowRule(index < shownTopics.count - 1)
                    }
                }
                Text("助手先看每个文件开头的说明，和问题有关才读全文，所以记忆多了也不会每次都占上下文。")
                    .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                    .lineSpacing(2).padding(.top, 8).padding(.horizontal, 2)
            }
        }
    }

    private func topicRow(_ path: String) -> some View {
        let folder = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : nil
        let file = path.split(separator: "/").last.map(String.init) ?? path
        let detail = LedgerAgentMemoryLayout.description(of: files[path] ?? "")
        var meta = [LedgerAgentBytes.text(files[path]?.utf8.count ?? 0)]
        if let date = updated[path] { meta.append(LedgerAgentArtifactAge.text(date)) }
        return HStack(alignment: .top, spacing: 12) {
            LedgerAgentRowTile(systemImage: "doc.text")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    if let folder {
                        Text(verbatim: folder + "/").balancedMono(size: 12.5).foregroundStyle(BalancedPalette.meta)
                    }
                    Text(verbatim: file).balancedMono(size: 13, weight: .medium).foregroundStyle(BalancedPalette.ink)
                }
                .lineLimit(1)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                Text(verbatim: meta.joined(separator: " · "))
                    .balancedFont(size: 11.5).foregroundStyle(BalancedPalette.meta)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(BalancedPalette.edge).padding(.top, 12).accessibilityHidden(true)
        }
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var cloudSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            BalancedSectionLabel(text: String(localized: "云端")).padding(.top, 20).padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    LedgerAgentRowTile(systemImage: "arrow.triangle.2.circlepath", size: 34, onWell: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上次同步").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        if memorySync.running {
                            Text("正在同步…").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        } else {
                            Text(memorySync.lastSynced.map { $0.formatted(.relative(presentation: .named)) } ?? String(localized: "还没有"))
                                .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    Spacer(minLength: 8)
                    Button { Task { await memorySync.syncNow() } } label: {
                        Group {
                            if memorySync.running { ProgressView().controlSize(.small) } else { Text("立即同步") }
                        }
                        .balancedFont(size: 13, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(BalancedPalette.page, in: Capsule())
                        .overlay(Capsule().stroke(BalancedPalette.edge, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(memorySync.running)
                    .accessibilityIdentifier("ledger-agent-memory-sync")
                }
                if let syncError = memorySync.error {
                    Text(syncError).balancedFont(size: 12).foregroundStyle(BalancedPalette.expense)
                }
                Text("记忆同步到账本仓库的 agent-memory 分支，其它设备读同一份，也会把学到的写回来。两边同时改了同一个文件时按行合并。")
                    .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).lineSpacing(2)
            }
            .padding(14)
            .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    /// The first lines of a file's text, without the front matter or the
    /// Markdown marks, as a preview.
    static func preview(of content: String) -> String {
        let body = LedgerAgentMemoryLayout.splitFrontMatter(content).1
        return body.split(separator: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#-* ").union(.whitespaces)) }
            .filter { !$0.isEmpty }
            .prefix(4)
            .joined(separator: "\n")
    }

    // MARK: Request

    /// 告诉助手要改什么: the request goes to a new conversation, where the
    /// assistant changes the files with its memory tools.
    private var requestBar: some View {
        HStack(spacing: 8) {
            TextField("告诉助手要更改或删除什么", text: $request, axis: .vertical)
                .lineLimit(1...4)
                .focused($requesting)
                .submitLabel(.send)
                .onSubmit(sendRequest)
                .accessibilityIdentifier("ledger-agent-memory-request")
            Button(action: sendRequest) {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                              ? BalancedPalette.edge : BalancedPalette.ink))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().stroke(BalancedPalette.edge, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func sendRequest() {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        request = ""
        requesting = false
        if !sessions.current.isRunning, !sessions.busyElsewhere { sessions.startNew() }
        sessions.queuedQuestion = String(localized: "改一下你的记忆：\(text)\n（先看 MEMORY.md 和相关的记忆文件，用 edit_memory / write_memory 改，改完告诉我改了哪些文件。）")
        dismiss()
    }

    private func reload() { Task { await load() } }

    private func load() async {
        guard let repository = session.localRepository else { return }
        files = await repository.workspace.agentMemoryFiles()
        let folder = repository.workspace.agentMemoryLocation
        var dates: [String: Date] = [:]
        for path in files.keys {
            if let date = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[path] = date
            }
        }
        updated = dates
        loaded = true
    }

    private func clear() {
        guard let repository = session.localRepository else { return }
        Task {
            await repository.workspace.clearAgentMemory()
            LedgerAgentCloudSync.shared.localChanged()
            await load()
        }
    }
}

/// One memory file, edited as plain Markdown.
struct LedgerAgentMemoryFileView: View {
    let path: String
    let onChange: () -> Void
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var saved = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var confirmingDelete = false
    @FocusState private var editing: Bool

    private var isIndex: Bool { path == LedgerAgentMemoryLayout.indexName }
    private var limit: Int { isIndex ? LedgerAgentMemoryLayout.maxIndexBytes : LedgerAgentMemoryLayout.maxFileBytes }
    private var bytes: Int { text.utf8.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let error {
                    StatusBanner(message: error) { self.error = nil }.padding(.bottom, 12)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: path).balancedMono(size: 12.5).foregroundStyle(BalancedPalette.meta)
                    Spacer(minLength: 8)
                    Text("\(LedgerAgentBytes.text(bytes)) / \(LedgerAgentBytes.text(limit))")
                        .balancedFont(size: 12)
                        .foregroundStyle(bytes > limit ? BalancedPalette.expense : BalancedPalette.meta)
                }
                LedgerAgentGauge(fraction: Double(bytes) / Double(limit)).padding(.top, 8)
                ZStack(alignment: .topLeading) {
                    if text.isEmpty && loaded {
                        Text(isIndex ? "## 偏好\n- 说「这个月」指自然月\n- 美团外卖记 Expenses:Food:Delivery" : "- 一条一行")
                            .balancedMono(size: 13)
                            .foregroundStyle(BalancedPalette.edge)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .balancedMono(size: 13)
                        .focused($editing)
                        .frame(minHeight: 360)
                        .scrollContentBackground(.hidden)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ledger-agent-memory-editor")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 14)
                LedgerAgentNote(systemImage: "lightbulb",
                                text: isIndex
                                    ? String(localized: "一条一行，写成助手下次可以直接照做的话。不要写密码、验证码或卡号。")
                                    : String(localized: "开头 --- 之间的 description 是助手决定要不要读这个文件的依据。"))
                    .padding(.top, 12)
                if !saved.isEmpty {
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Text(isIndex ? "清空总览" : "删除这个文件")
                            .balancedFont(size: 15, weight: .medium)
                            .foregroundStyle(BalancedPalette.expense)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .terminalNativeChrome()
        .ledgerSubpageChrome(isIndex ? String(localized: "总览") : path, actions: AnyView(
            Button { save(text) } label: {
                Text("保存").font(.system(size: 16, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(!loaded || text == saved ? BalancedPalette.meta : BalancedPalette.ink)
            .disabled(!loaded || text == saved)
            .accessibilityIdentifier("ledger-agent-memory-save")
        ))
        .privacySensitive()
        .confirmationDialog(isIndex ? "清空总览？" : "删除这个记忆文件？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(isIndex ? "清空" : "删除", role: .destructive) { save("", leave: !isIndex) }
        }
        .task { await load() }
    }

    private func load() async {
        guard let repository = session.localRepository else { return }
        text = (await repository.workspace.agentMemoryFiles()[path] ?? "").trimmingCharacters(in: .newlines)
        saved = text
        loaded = true
    }

    private func save(_ content: String, leave: Bool = false) {
        guard let repository = session.localRepository else { return }
        if content.utf8.count > limit {
            error = String(localized: "这个文件太长了，请删掉、合并一些条目，或挪到别的主题文件（最多约 \(limit) 字节）。")
            return
        }
        Task {
            do {
                try await repository.workspace.saveAgentMemoryFile(path, text: content)
                LedgerAgentCloudSync.shared.localChanged()
                text = content.trimmingCharacters(in: .whitespacesAndNewlines)
                saved = text
                editing = false
                error = nil
                onChange()
                if leave { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Starts a topic file: a path and the one line that says when to read it.
struct LedgerAgentMemoryNewFileView: View {
    let existing: Set<String>
    let onCreate: () -> Void
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var description = ""
    @State private var error: String?

    var body: some View {
        Form {
            if let error { Section { StatusBanner(message: error) { self.error = nil } } }
            Section {
                TextField("merchants 或 accounts/credit-cards", text: $path)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .balancedMono(size: 13)
            } header: { Text("文件名") } footer: {
                Text("小写英文、数字和 -，最多两层目录，.md 可以不写。")
            }
            Section {
                TextField("例如：信用卡账单日、还款日和还款账户", text: $description)
            } header: { Text("什么时候该读它") }
        }
        .navigationTitle("新建主题文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("创建") { create() }
                    .disabled(path.trimmingCharacters(in: .whitespaces).isEmpty || description.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func create() {
        guard let clean = LedgerAgentMemoryLayout.clean(path), clean != LedgerAgentMemoryLayout.indexName else {
            error = String(localized: "文件名只能用小写英文、数字和 -，最多两层目录。")
            return
        }
        guard !existing.contains(clean) else {
            error = String(localized: "已经有 \(clean) 了。")
            return
        }
        guard let repository = session.localRepository else { return }
        Task {
            do {
                try await repository.workspace.saveAgentMemoryFile(clean, text: LedgerAgentMemoryLayout.withDescription("", description))
                LedgerAgentCloudSync.shared.localChanged()
                onCreate()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// The recap at the bottom of a conversation: what was asked, found and
/// changed, so a user coming back knows where things stand.
struct LedgerAgentRecapCard: View {
    let recap: LedgerAgentRecap?
    let isCurrent: Bool
    let isWorking: Bool
    let error: String?
    let onSummarize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                BalancedSectionLabel(text: String(localized: "回顾"))
                Spacer()
                if isWorking {
                    ProgressView().controlSize(.mini)
                } else if recap != nil {
                    Button(action: onSummarize) {
                        Text(isCurrent ? "重新总结" : "更新").balancedFont(size: 12.5)
                            .foregroundStyle(BalancedPalette.meta)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ledger-agent-recap-refresh")
                }
            }
            if let recap {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(recap.points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "·").balancedFont(size: 14, weight: .semibold).foregroundStyle(BalancedPalette.meta)
                            Text(point).balancedFont(size: 13.5).foregroundStyle(BalancedPalette.secondary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                    }
                }
                .opacity(isCurrent ? 1 : 0.6)
                if !isCurrent {
                    Text("之后又聊了几句，点「更新」重新总结。").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                }
            } else if !isWorking {
                Button(action: onSummarize) {
                    Label("总结这次对话", systemImage: "text.append")
                        .balancedFont(size: 13.5).foregroundStyle(BalancedPalette.ink)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ledger-agent-recap")
            } else {
                Text("正在总结…").balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
            }
            if let error, !isWorking {
                Text(error).balancedFont(size: 12).foregroundStyle(BalancedPalette.expense).lineLimit(3)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { BalancedPalette.ruleStrong.frame(width: 2) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-agent-recap-card")
    }
}
#endif
