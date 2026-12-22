#if os(iOS)
import SwiftUI

/// 技能 — the instructions the ledger assistant loads on demand: how to import
/// a bank's statement, how this person likes the ledger kept. The prompt only
/// lists their names; a body is read when the model needs it.
struct LedgerAgentSkillsView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var settings = LedgerAgentSkillSettings.shared
    @State private var catalog: LedgerAgentSkillCatalog?
    @State private var error: String?
    @State private var loading = true
    @State private var reading: LedgerAgentSkill?
    @State private var source: Source = .all
    @State private var query = ""

    /// Which skills the list shows: all, those written in the ledger, or the
    /// ones that ship with the app.
    private enum Source: Hashable { case all, ledger, builtin }

    private var skills: [LedgerAgentSkill] { catalog?.skills ?? [] }
    private var ledgerCount: Int { skills.filter { !$0.isBuiltIn }.count }
    private var builtInCount: Int { skills.filter(\.isBuiltIn).count }
    private var enabledCount: Int { skills.filter { settings.isEnabled($0.name) }.count }

    private var shown: [LedgerAgentSkill] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return skills.filter { skill in
            switch source {
            case .all: true
            case .ledger: !skill.isBuiltIn
            case .builtin: skill.isBuiltIn
            }
        }
        .filter { words.isEmpty || $0.name.localizedCaseInsensitiveContains(words)
            || $0.description.localizedCaseInsensitiveContains(words) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let error {
                    StatusBanner(message: error) { self.error = nil }.padding(.bottom, 12)
                }
                if loading, catalog == nil {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在读取技能…").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                } else if session.localRepository == nil {
                    placeholder(symbol: "icloud.slash", title: String(localized: "没有技能"),
                                text: String(localized: "技能只读本地账本。连到服务端的账本没有技能。"))
                } else if skills.isEmpty {
                    placeholder(symbol: "book.closed", title: String(localized: "还没有技能"),
                                text: String(localized: "和 Pilot 说「以后都这样做」并讲清楚步骤，它会写成一份技能。"))
                } else {
                    summary
                    if skills.count > 6 {
                        LedgerAgentSearchField(prompt: "搜索技能", text: $query, identifier: "ledger-agent-skills-query")
                            .padding(.top, 14)
                    }
                    if ledgerCount > 0, builtInCount > 0 {
                        LedgerCardSegments(options: [Source.all, .ledger, .builtin], selection: $source,
                                           title: sourceTitle, identifier: { "ledger-agent-skills-filter-\($0)" })
                            .padding(.top, 14)
                    }
                    list
                    note
                }
                problems
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .terminalNativeChrome()
        .ledgerSubpageChrome(String(localized: "技能"))
        .privacySensitive()
        .task { await load() }
        .sheet(item: $reading) { skill in
            LedgerAgentSkillBodyView(skill: skill)
        }
    }

    private func sourceTitle(_ source: Source) -> String {
        switch source {
        case .all: String(localized: "全部 \(skills.count)")
        case .ledger: String(localized: "账本 \(ledgerCount)")
        case .builtin: String(localized: "内置 \(builtInCount)")
        }
    }

    // MARK: Parts

    /// How many are on, as one line over the list.
    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(enabledCount) 个已开启")
                .balancedFont(size: LedgerType.title, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
            Text("共 \(skills.count) 个")
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.meta)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ledger-agent-skills-summary")
    }

    @ViewBuilder private var list: some View {
        if shown.isEmpty {
            Text("没有找到相关的技能")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .frame(maxWidth: .infinity).padding(.top, 48)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, skill in
                    row(skill).ledgerAgentRowRule(index < shown.count - 1)
                }
            }
            .padding(.top, 8)
        }
    }

    private var note: some View {
        LedgerAgentNote(systemImage: "info.circle",
                        text: String(localized: "关掉的技能不会出现在 Pilot 每轮的清单里，也用不了，开关只在这台设备上生效。技能内容属于账本，改动随 Git 同步；内置技能也能改、能删，和 Pilot 说一声就行。"))
            .padding(.top, 20)
    }

    @ViewBuilder private var problems: some View {
        if let problems = catalog?.problems, !problems.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                BalancedSectionLabel(text: String(localized: "读不了的技能"), aside: "\(problems.count)")
                    .padding(.bottom, 6)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(problems, id: \.path) { problem in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: problem.path).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                            Text(problem.error).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("这几份 SKILL.md 会被跳过，不影响 Pilot 回答。改好格式后回到这一页会重新读取。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                .padding(14)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            }
            .padding(.top, 24)
        }
    }

    private func placeholder(symbol: String, title: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
            Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 80)
    }

    private func row(_ skill: LedgerAgentSkill) -> some View {
        let on = settings.isEnabled(skill.name)
        return HStack(alignment: .center, spacing: 12) {
            Button { reading = skill } label: {
                HStack(alignment: .top, spacing: 12) {
                    LedgerAgentRowTile(systemImage: skill.isBuiltIn ? "sparkles" : "book.closed", dimmed: !on)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(skill.name)
                                .balancedFont(size: LedgerType.body, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                                .lineLimit(1)
                            LedgerAgentTag(text: skill.sourceTitle)
                        }
                        Text(skill.description)
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.meta)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .opacity(on ? 1 : 0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(on ? "" : String(localized: "已关闭"))
            .accessibilityIdentifier("ledger-agent-skill-\(skill.name)")
            Toggle("", isOn: Binding(get: { settings.isEnabled(skill.name) },
                                     set: { settings.setEnabled($0, name: skill.name) }))
                .labelsHidden()
                .tint(BalancedPalette.fill)
                .accessibilityLabel(Text(skill.name))
                .accessibilityIdentifier("ledger-agent-skill-toggle-\(skill.name)")
        }
        .padding(.vertical, 12)
        .frame(minHeight: 44)
    }

    private func load() async {
        guard let repository = session.localRepository else {
            loading = false
            return
        }
        loading = true
        defer { loading = false }
        do {
            let root = try await repository.workspace.withCurrentSnapshot { _, url in url.path }
            catalog = try await LedgerAgentSkillCatalog.load(workspaceRoot: root, disabled: settings.disabled)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One skill, read-only: what it is, whether this device offers it, and the
/// text the assistant follows, as it is in the ledger.
struct LedgerAgentSkillBodyView: View {
    let skill: LedgerAgentSkill
    @ObservedObject private var settings = LedgerAgentSkillSettings.shared
    @Environment(\.dismiss) private var dismiss

    private var lineCount: Int {
        skill.body.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 12) {
                        LedgerAgentRowTile(systemImage: skill.isBuiltIn ? "sparkles" : "book.closed", size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: skill.name)
                                .balancedFont(size: LedgerType.title, weight: .semibold)
                                .foregroundStyle(BalancedPalette.ink)
                            HStack(spacing: 6) {
                                LedgerAgentTag(text: skill.sourceTitle)
                                Text("\(lineCount) 行 · \(LedgerAgentBytes.text(skill.body.utf8.count))")
                                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    Text(skill.description)
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineSpacing(3)
                        .padding(.top, 14)
                    HStack {
                        Text("让 Pilot 使用").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        Spacer()
                        Toggle("让 Pilot 使用", isOn: Binding(get: { settings.isEnabled(skill.name) },
                                                         set: { settings.setEnabled($0, name: skill.name) }))
                            .labelsHidden()
                            .tint(BalancedPalette.fill)
                            .accessibilityIdentifier("ledger-agent-skill-detail-toggle")
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                    .padding(.top, 16)
                    BalancedSectionLabel(text: String(localized: "指令内容"))
                        .padding(.top, 20)
                        .padding(.bottom, 6)
                    Text(verbatim: skill.body)
                        .balancedMono(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                }
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 28, trailing: 16))
            }
            .navigationTitle("技能")
            .navigationBarTitleDisplayMode(.inline)
            .terminalNativeChrome()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .privacySensitive()
    }
}
#endif
