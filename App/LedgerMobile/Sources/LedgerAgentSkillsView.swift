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
        LedgerUICardFormPage(margin: 16, top: 8, bottom: 32, parts: parts)
        .ledgerToast($error)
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

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if loading, catalog == nil {
            parts.append(.content(id: "loading", LedgerUIPilotEmpty(title: String(localized: "正在读取技能…"))))
        } else if session.localRepository == nil {
            parts.append(.content(id: "nowhere", LedgerUIPilotEmpty(
                symbol: "icloud.slash", title: String(localized: "没有技能"),
                text: String(localized: "技能只读本地账本。连到服务端的账本没有技能。"))))
        } else if skills.isEmpty {
            parts.append(.content(id: "none", LedgerUIPilotEmpty(
                symbol: "book.closed", title: String(localized: "还没有技能"),
                text: String(localized: "和 Pilot 说「以后都这样做」并讲清楚步骤，它会写成一份技能。"))))
        } else {
            parts.append(.content(id: "summary", LedgerUISkillSummary(title: String(localized: "\(enabledCount) 个已开启"),
                                                                      detail: String(localized: "共 \(skills.count) 个"))))
            if skills.count > 6 {
                parts.append(.content(id: "search", LedgerUISkillSearch(text: query, write: LedgerUIFormAction { query = $0 }), gap: 14))
            }
            if ledgerCount > 0, builtInCount > 0 { parts.append(.content(id: "sources", sources, gap: 14)) }
            parts += rows
            parts.append(.content(id: "note", LedgerUIPilotNote(
                symbol: "info.circle",
                text: String(localized: "关掉的技能不会出现在 Pilot 每轮的清单里，也用不了，开关只在这台设备上生效。技能内容属于账本，改动随 Git 同步；内置技能也能改、能删，和 Pilot 说一声就行。")), gap: 20))
        }
        if let problems = catalog?.problems, !problems.isEmpty {
            parts.append(.content(id: "problems", LedgerUISkillProblems(problems: problems.map { .init(path: $0.path, reason: $0.error) }), gap: 24))
        }
        return parts
    }

    private var sources: LedgerUISegmentsBar {
        let options = [Source.all, .ledger, .builtin]
        return LedgerUISegmentsBar(
            titles: options.map { sourceTitle($0) }, identifiers: options.map { "ledger-agent-skills-filter-\($0)" },
            chosen: options.firstIndex(of: source) ?? 0, choose: LedgerUIFormAction { source = options[$0] })
    }

    private var rows: [LedgerUICardPart] {
        let shown = self.shown
        guard !shown.isEmpty else {
            return [.content(id: "unfound", LedgerUIFormWords(text: String(localized: "没有找到相关的技能"),
                                                              insets: NSDirectionalEdgeInsets(top: 48, leading: 0, bottom: 0, trailing: 0), centered: true))]
        }
        return shown.enumerated().map { index, skill in
            .content(id: "skill-" + skill.name, LedgerUISkillRow(
                name: skill.name, detail: skill.description, source: skill.sourceTitle, symbol: skill.symbol,
                on: settings.isEnabled(skill.name), ruled: index < shown.count - 1,
                read: LedgerUIFormAction { reading = skill },
                turn: LedgerUIFormAction { settings.setEnabled($0, name: skill.name) }), gap: index == 0 ? 8 : 0)
        }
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
            LedgerUICardFormPage(margin: 16, top: 12, bottom: 28, parts: [
                .content(id: "head", LedgerUISkillHead(
                    name: skill.name, source: skill.sourceTitle,
                    size: String(localized: "\(lineCount) 行 · \(LedgerAgentBytes.text(skill.body.utf8.count))"), symbol: skill.symbol)),
                .content(id: "about", LedgerUISetupNote(text: skill.description, token: .secondary, lineSpacing: 3, side: 0), gap: 14),
                .content(id: "switch", LedgerUIPilotSwitch(
                    id: "ledger-agent-skill-detail-toggle", title: String(localized: "让 Pilot 使用"), on: settings.isEnabled(skill.name),
                    turn: LedgerUIFormAction { settings.setEnabled($0, name: skill.name) }), gap: 16),
                .content(id: "body", LedgerUISkillText(text: skill.body), gap: 20),
            ])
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

private extension LedgerAgentSkill {
    var symbol: String { isBuiltIn ? "sparkles" : "book.closed" }
}
#endif
