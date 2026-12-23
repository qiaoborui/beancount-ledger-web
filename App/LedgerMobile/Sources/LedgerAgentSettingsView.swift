#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// Pilot 设置 — which model answers, how much it may do on its own, what it
/// remembers, and what it can use. One short list: every row says its current
/// value and opens its own page, so nothing needs a paragraph under it.
///
/// The pages are UIKit (`LedgerUIColumnController`) under SwiftUI's bar and
/// stack, which the pages pushed from here (技能, iCloud 同步, the terminal)
/// share.
struct LedgerAgentSettingsView: View {
    /// AI 开账 opens this before a ledger exists. Only the model and key page
    /// applies then, so that page is the whole sheet.
    var modelOnly = false

    var body: some View {
        if modelOnly {
            LedgerAgentModelSettingsPage()
        } else {
            LedgerAgentSettingsRootPage()
        }
    }
}

/// Where a settings page leads.
enum LedgerAgentSettingsRoute: Hashable {
    case model, picker, unlock, memory, sync, skills, tools, linux, advanced, terminal
    case files(String)
}

/// The page a route opens, on the same stack.
struct LedgerAgentSettingsDestination: View {
    let route: LedgerAgentSettingsRoute

    var body: some View {
        switch route {
        case .model: LedgerAgentModelSettingsPage()
        case .picker: LedgerAgentModelPickerPage()
        case .unlock: LedgerAssistantUnlockView()
        case .memory: LedgerAgentMemoryView()
        case .sync: LedgerAgentSyncView()
        case .skills: LedgerAgentSkillsView()
        case .tools: LedgerAgentToolsPage()
        case .linux: LedgerLinuxSettingsPage()
        case .advanced: LedgerAgentAdvancedPage()
        case .terminal: LedgerLinuxTerminalScreen()
        case let .files(path): LedgerLinuxFilesView(path: path)
        }
    }
}

private struct LedgerAgentSettingsRootPage: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var route: LedgerAgentSettingsRoute?

    var body: some View {
        let open: (LedgerAgentSettingsRoute) -> Void = { route = $0 }
        LedgerUIKitPage { LedgerAgentSettingsController(demo: session.isDemoMode, workspace: session.localRepository?.workspace, open: open) }
            .ledgerUIKitPageChrome(String(localized: "Pilot 设置"))
            .accessibilityIdentifier("ledger-agent-settings-list")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(item: $route) { LedgerAgentSettingsDestination(route: $0) }
    }
}

private struct LedgerAgentModelSettingsPage: View {
    @Environment(\.dismiss) private var dismiss
    @State private var route: LedgerAgentSettingsRoute?

    var body: some View {
        let open: (LedgerAgentSettingsRoute) -> Void = { route = $0 }
        LedgerUIKitPage { LedgerAgentModelSettingsController(open: open) }
            .ledgerUIKitPageChrome(String(localized: "模型与密钥"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(item: $route) { LedgerAgentSettingsDestination(route: $0) }
    }
}

// MARK: - Pilot 设置

/// The settings list itself: the model and its thinking effort, 写入账本,
/// 记忆, 建议, 能力, and the page for what rarely changes.
@MainActor
private final class LedgerAgentSettingsController: LedgerUIColumnController {
    private let settings = LedgerAgentSettings.shared
    private let skills = LedgerAgentSkillSettings.shared
    private let sync = LedgerAgentCloudSync.shared
    private let demo: Bool
    private let workspace: LocalLedgerWorkspace?
    private let open: (LedgerAgentSettingsRoute) -> Void

    private let entry = LedgerAgentEntryCard()
    private let modelRow = LedgerAgentModelHeader(chevron: true)
    private let thinkingHint = UILabel()
    private let thinking = LedgerUISegments<LedgerAgentThinking>(title: \.title, identifier: { "ledger-agent-thinking-\($0.rawValue)" })
    private var policies: [(LedgerAgentWritePolicy, LedgerAgentPolicyCard)] = []
    private let steps = LedgerUISegments<LedgerAgentStepsDisplay>(title: \.title, identifier: { "ledger-agent-steps-\($0.rawValue)" })
    private let stepsNote = LedgerUI.note("")
    private let memoryPill = LedgerUIStatusPill()
    private let syncPill = LedgerUIStatusPill()
    private var assists: UISwitch!
    private var suggestions: UISwitch!
    private var dislikesRow: LedgerUICardRow!
    private let dislikesValue = UILabel()
    private var dislikes: [String] = []
    private let skillsValue = UILabel()
    private let linuxPill = LedgerUIStatusPill()
    private let consent = LedgerAgentConsentCard()

    init(demo: Bool, workspace: LocalLedgerWorkspace?, open: @escaping (LedgerAgentSettingsRoute) -> Void) {
        self.demo = demo
        self.workspace = workspace
        self.open = open
        super.init(top: 6)
    }

    required init?(coder: NSCoder) { nil }

    override func build() {
        let open = self.open
        if LedgerAssistantAccess.purchasesEnabled {
            entry.onTap = { open(.unlock) }
            add(entry, gap: 0)
            column.setCustomSpacing(14, after: entry)
        }
        add(modelCard(), gap: 14)
        add(LedgerUICardLabel(String(localized: "写入账本")))
        add(policyChoices())

        add(LedgerUICardLabel(String(localized: "对话显示")))
        steps.onSelect = { UserDefaults.standard.set($0.rawValue, forKey: LedgerAgentStepsDisplay.storageKey); self.queueApply() }
        let stepsCard = LedgerUICard(padding: 12, [steps, LedgerUI.notePadded(stepsNote)])
        stepsCard.accessibilityIdentifier = "ledger-agent-steps-display"
        add(stepsCard)

        add(LedgerUICardLabel(String(localized: "记忆与记录")))
        add(memoryTiles())

        add(LedgerUICardLabel(String(localized: "建议")))
        let settings = self.settings
        assists = LedgerUI.toggle(settings.assists, identifier: "ledger-agent-assists", label: String(localized: "智能建议")) {
            settings.setAssists($0)
        }
        suggestions = LedgerUI.toggle(settings.suggestions, identifier: "ledger-agent-suggestions", label: String(localized: "推荐问题")) {
            settings.setSuggestions($0)
        }
        dislikesValue.numberOfLines = 1
        dislikesRow = LedgerUICardRow(symbol: "hand.thumbsdown", title: String(localized: "不喜欢的问题"),
                                      detail: String(localized: "少推荐同类的问题"),
                                      trailing: [dislikesValue, LedgerUI.chevron()]) { [weak self] in self?.offerClearingDislikes() }
        dislikesRow.accessibilityIdentifier = "ledger-agent-dislikes"
        dislikesRow.isHidden = true
        add(LedgerUICard([
            LedgerUICardRow(symbol: "wand.and.stars", title: String(localized: "智能建议"),
                            detail: String(localized: "回顾、预测下一句、给对话起名"), trailing: [assists]),
            LedgerUICardRow(symbol: "bubble.left", title: String(localized: "推荐问题"),
                            detail: String(localized: "空白对话里的「试试」"), trailing: [suggestions]),
            dislikesRow,
        ]))

        add(LedgerUICardLabel(String(localized: "能力")))
        add(capabilities())
        add(LedgerUICardLabel(String(localized: "数据授权")))
        add(consent)

        var advanced = UIButton.Configuration.plain()
        advanced.attributedTitle = AttributedString(String(localized: "高级设置"), attributes: AttributeContainer([
            .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta),
        ]))
        advanced.image = LedgerAgentRowType.symbol("chevron.right", size: 12, weight: .semibold)?
            .withTintColor(.ledgerThemed(.meta), renderingMode: .alwaysOriginal)
        advanced.imagePlacement = .trailing
        advanced.imagePadding = 6
        let advancedButton = UIButton(configuration: advanced)
        advancedButton.accessibilityIdentifier = "ledger-agent-advanced"
        advancedButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        advancedButton.addAction(UIAction { _ in open(.advanced) }, for: .touchUpInside)
        add(advancedButton, gap: 14)

        watch(settings.objectWillChange)
        watch(skills.objectWillChange)
        watch(sync.objectWillChange)
        watch(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // What another page changed (内置 Linux is not observed).
        apply()
        loadDislikes()
    }

    private func loadDislikes() {
        guard let workspace else { return }
        Task { [weak self] in
            let dislikes = await workspace.agentStarterDislikes()
            self?.dislikes = dislikes
            self?.apply()
        }
    }

    /// Lists what was marked 不喜欢, with a way to start over.
    private func offerClearingDislikes() {
        guard let workspace else { return }
        let alert = UIAlertController(title: String(localized: "不喜欢的问题"), message: dislikes.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "清空"), style: .destructive) { [weak self] _ in
            Task {
                try? await workspace.clearAgentStarterDislikes()
                self?.loadDislikes()
            }
        })
        present(alert, animated: true)
    }

    /// The model, which opens 模型与密钥, and its thinking effort right under it.
    private func modelCard() -> UIView {
        let open = self.open
        modelRow.onTap = { open(.model) }
        modelRow.accessibilityIdentifier = "ledger-agent-settings-model"
        let title = LedgerUI.label(String(localized: "思考强度"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        thinkingHint.numberOfLines = 1
        thinkingHint.adjustsFontSizeToFitWidth = true
        thinkingHint.minimumScaleFactor = 0.85
        thinkingHint.textAlignment = .right
        let head = LedgerUI.stack([title, LedgerUI.spacer(), thinkingHint], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
        let settings = self.settings
        thinking.onSelect = { settings.select(thinking: $0) }
        let effort = LedgerUI.stack([LedgerUI.padded(head, UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)), thinking], spacing: 8)
        effort.accessibilityIdentifier = "ledger-agent-thinking"
        let card = LedgerAgentCardSurface(radius: 24)
        let stack = LedgerUI.stack([modelRow, effort], spacing: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        return card
    }

    /// 写入账本: each choice says what it means, so none needs a footer.
    private func policyChoices() -> UIView {
        let settings = self.settings
        policies = LedgerAgentWritePolicy.allCases.map { policy in
            let card = LedgerAgentPolicyCard(policy)
            card.onTap = { [weak self] in
                settings.setWritePolicy(policy)
                self?.paintPolicies(animated: true)
            }
            return (policy, card)
        }
        let stack = LedgerUI.stack(policies.map(\.1), spacing: 8)
        stack.accessibilityIdentifier = "ledger-agent-write-policy"
        return stack
    }

    private func paintPolicies(animated: Bool) {
        for (policy, card) in policies { card.setSelected(settings.writePolicy == policy, animated: animated) }
    }

    private func memoryTiles() -> UIView {
        let open = self.open
        let memory = LedgerUICardTile(symbol: "brain", title: String(localized: "记忆"),
                                      detail: String(localized: "Pilot 记住的偏好"), badge: memoryPill)
        memory.accessibilityIdentifier = "ledger-agent-memory"
        memory.onTap = { open(.memory) }
        var tiles: [UIView] = [memory]
        // The sync page names the user's other ledgers; 演示模式 hides it.
        if !demo {
            let sync = LedgerUICardTile(symbol: "icloud", title: String(localized: "iCloud 同步"),
                                        detail: String(localized: "删掉 App 也能找回"), badge: syncPill)
            sync.accessibilityIdentifier = "ledger-agent-sync"
            sync.onTap = { open(.sync) }
            tiles.append(sync)
        } else {
            tiles.append(UIView())
        }
        let row = LedgerUI.stack(tiles, axis: .horizontal, spacing: 10)
        row.distribution = .fillEqually
        return row
    }

    private func capabilities() -> UIView {
        let open = self.open
        skillsValue.numberOfLines = 1
        let skills = LedgerUICardRow(symbol: "book.closed", title: String(localized: "技能"),
                                     detail: String(localized: "写在账本 skills/ 里，随 Git 同步"),
                                     trailing: [skillsValue, LedgerUI.chevron()]) { open(.skills) }
        skills.accessibilityIdentifier = "ledger-agent-skills"
        let tools = LedgerUICardRow(symbol: "wrench.and.screwdriver", title: String(localized: "可用工具"),
                                    detail: String(localized: "读写账本、查询、计算")) { open(.tools) }
        tools.accessibilityIdentifier = "ledger-agent-tools"
        var rows: [UIView] = [skills, tools]
        if LedgerLinuxMachine.engineAvailable {
            let linux = LedgerUICardRow(symbol: "terminal", title: String(localized: "内置 Linux"),
                                        detail: String(localized: "让 Pilot 运行脚本"),
                                        trailing: [linuxPill, LedgerUI.chevron()]) { open(.linux) }
            linux.accessibilityIdentifier = "ledger-agent-linux"
            rows.append(linux)
        }
        return LedgerUICard(rows)
    }

    override func apply() {
        guard isViewLoaded else { return }
        entry.apply()
        modelRow.set(title: settings.modelTitle, detail: modelDetail)
        LedgerUI.set(thinkingHint, settings.effectiveThinking.hint ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
        thinking.set(options: settings.supportedThinking, selection: settings.effectiveThinking)
        paintPolicies(animated: false)
        let display = UserDefaults.standard.string(forKey: LedgerAgentStepsDisplay.storageKey)
            .flatMap(LedgerAgentStepsDisplay.init(rawValue:)) ?? .standard
        steps.set(options: LedgerAgentStepsDisplay.allCases, selection: display)
        LedgerUI.set(stepsNote, display.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        let on = String(localized: "已开启"), off = String(localized: "已关闭")
        memoryPill.set(settings.usesMemory ? on : off, on: settings.usesMemory)
        syncPill.set(sync.isOn ? on : off, on: sync.isOn)
        if assists.isOn != settings.assists { assists.setOn(settings.assists, animated: true) }
        if suggestions.isOn != settings.suggestions { suggestions.setOn(settings.suggestions, animated: true) }
        dislikesRow.isHidden = dislikes.isEmpty
        LedgerUI.set(dislikesValue, String(localized: "\(dislikes.count) 个"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        // What the 技能 row says on the right. The catalog itself takes a read
        // of the ledger, so the list keeps only the part this device decided.
        let disabled = skills.disabled.count
        skillsValue.isHidden = disabled == 0
        LedgerUI.set(skillsValue, String(localized: "\(disabled) 个已关闭"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        let linuxOn = LedgerLinuxMachine.isEnabled
        linuxPill.set(linuxOn ? on : off, on: linuxOn)
        consent.apply()
    }

    private var modelDetail: String {
        if settings.isLocked { return settings.providerTitle + " · " + String(localized: "未解锁") }
        return settings.isConfigured ? settings.providerTitle : settings.providerTitle + " · " + String(localized: "未完成设置")
    }
}

/// The model's well, name and provider, which `LedgerAgentSettingsController`
/// opens 模型与密钥 from and 模型与密钥 heads itself with.
@MainActor
private final class LedgerAgentModelHeader: LedgerUIPressable {
    private let title = LedgerUI.label(font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink), lines: 1)
    private let detail = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
    let trailing: UIStackView

    init(chevron: Bool, trailing: [UIView] = []) {
        self.trailing = LedgerUI.stack(trailing + (chevron ? [LedgerUI.chevron()] : []), axis: .horizontal, spacing: 8, alignment: .center)
        super.init(frame: .zero)
        pressedFill = .clear
        let text = LedgerUI.stack([title, detail], spacing: 2)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        hold(LedgerUI.stack([LedgerUIIconWell("sparkles", size: 44, inverted: true), text, self.trailing],
                            axis: .horizontal, spacing: 12, alignment: .center))
        if !chevron {
            isUserInteractionEnabled = false
            accessibilityTraits = .staticText
        }
    }

    required init?(coder: NSCoder) { nil }

    func set(title: String, detail: String) {
        LedgerUI.set(self.title, title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
        LedgerUI.set(self.detail, detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        accessibilityLabel = title + "，" + detail
    }
}

/// One 写入账本 choice: a radio mark, its name and what it means, outlined in
/// ink while it is the choice.
@MainActor
private final class LedgerAgentPolicyCard: LedgerUIPressable {
    private let surface = LedgerAgentCardSurface(radius: 18)
    private let mark = UIView()
    private let dot = UIView()
    private var chosen: Bool?

    init(_ policy: LedgerAgentWritePolicy) {
        super.init(frame: .zero)
        radius = 18
        pressedFill = .clear
        surface.isUserInteractionEnabled = false
        surface.layer.borderColor = UIColor.ledgerThemed(.ink).cgColor
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        mark.layer.cornerRadius = 10
        dot.layer.cornerRadius = 4
        dot.backgroundColor = .ledgerThemed(.page)
        dot.translatesAutoresizingMaskIntoConstraints = false
        mark.addSubview(dot)
        let markBox = UIView()
        mark.translatesAutoresizingMaskIntoConstraints = false
        markBox.addSubview(mark)
        let title = LedgerUI.label(policy.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
        var head: [UIView] = [title]
        if policy == .tiered { head.append(LedgerUIStatusPill(String(localized: "推荐"), on: true)) }
        head.append(LedgerUI.spacer())
        let text = LedgerUI.stack([LedgerUI.stack(head, axis: .horizontal, spacing: 6, alignment: .center),
                                   LedgerUI.label(policy.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))], spacing: 4)
        let row = LedgerUI.stack([markBox, text], axis: .horizontal, spacing: 12, alignment: .top)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            markBox.widthAnchor.constraint(equalToConstant: 20),
            mark.leadingAnchor.constraint(equalTo: markBox.leadingAnchor),
            mark.topAnchor.constraint(equalTo: markBox.topAnchor, constant: 1),
            mark.widthAnchor.constraint(equalToConstant: 20),
            mark.heightAnchor.constraint(equalToConstant: 20),
            markBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 21),
            dot.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])
        hold(row, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        accessibilityIdentifier = "ledger-agent-write-policy-\(policy.rawValue)"
        accessibilityLabel = policy.title + "，" + policy.detail
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerAgentPolicyCard, _) in
            view.surface.layer.borderColor = UIColor.ledgerThemed(.ink).resolvedColor(with: view.traitCollection).cgColor
        }
    }

    required init?(coder: NSCoder) { nil }

    func setSelected(_ on: Bool, animated: Bool) {
        guard on != chosen else { return }
        chosen = on
        accessibilityTraits = on ? [.button, .selected] : .button
        let paint = {
            self.mark.backgroundColor = on ? .ledgerThemed(.ink) : LedgerUIPalette.well
            self.dot.alpha = on ? 1 : 0
            self.surface.layer.borderWidth = on ? 2 : 0
        }
        if animated { UIView.animate(withDuration: 0.2, animations: paint) } else { paint() }
    }
}

/// The purchase's row (`LedgerAssistantEntryLink`): where it stands, and the
/// way to the purchase page.
@MainActor
final class LedgerAgentEntryCard: LedgerUIPressable {
    private let store = LedgerAssistantStore.shared
    private let row = LedgerUICardRow(symbol: "sparkles", title: String(localized: "Pilot"), detail: "")
    private var watching: AnyCancellable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        radius = 24
        pressedFill = LedgerUIPalette.well.withAlphaComponent(0.5)
        hold(LedgerUICard([row]))
        accessibilityIdentifier = "assistant-entry"
        watching = store.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.apply() } }
        Task { await store.refreshAllowanceIfStale() }
        apply()
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        row.set(title: String(localized: "Pilot"), detail: store.access.shortStatus)
        accessibilityLabel = String(localized: "Pilot") + "，" + store.access.shortStatus
    }
}

/// Who the conversation goes to, and the way to take that back.
@MainActor
private final class LedgerAgentConsentCard: LedgerAgentCardSurface {
    private let settings = LedgerAgentSettings.shared
    private let title = LedgerUI.label(font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
    private let detail = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    private var revoke: UIButton!

    init() {
        super.init(radius: 20)
        let settings = self.settings
        revoke = LedgerUI.capsule(String(localized: "撤回"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.expense),
                                  fill: UIColor.ledgerThemed(.expense).withAlphaComponent(0.1), height: 32, horizontal: 12) {
            settings.revokeAIConsent()
        }
        revoke.accessibilityLabel = String(localized: "撤回授权")
        revoke.accessibilityIdentifier = "ai-consent-revoke"
        revoke.setContentHuggingPriority(.required, for: .horizontal)
        revoke.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = LedgerUI.stack([title, detail], spacing: 2)
        let row = LedgerUI.stack([LedgerUIIconWell("checkmark.shield"), text, revoke], axis: .horizontal, spacing: 12, alignment: .center)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        apply()
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        if settings.hasAIConsent {
            LedgerUI.set(title, String(localized: "发送对话给 \(settings.consentRecipient)"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, String(localized: "撤回后再次同意前不会发送任何内容"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        } else {
            LedgerUI.set(title, String(localized: "还没有同意发送对话"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, String(localized: "下次提问前会先问你"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
        revoke.isHidden = !settings.hasAIConsent
    }
}

// MARK: - 模型与密钥

/// 模型与密钥 — provider, model or custom endpoint, the Keychain key, and the
/// starred models. Also the whole sheet AI 开账 opens, since it has no ledger
/// to write into yet.
@MainActor
private final class LedgerAgentModelSettingsController: LedgerUIColumnController, UITextFieldDelegate {
    private let settings = LedgerAgentSettings.shared
    private let open: (LedgerAgentSettingsRoute) -> Void
    private let banner = LedgerUIStatusBanner()
    private let current = LedgerAgentModelHeader(chevron: false, trailing: [LedgerUIStatusPill()])
    private let chips = LedgerAgentProviderChips()
    /// What follows the chips, made again when its shape changes.
    private let body = UIStackView()
    private var shape: [String] = []
    private var customCard: LedgerAgentCustomCard?
    private let keyField = UITextField()
    private var saveKey: UIButton?
    private let favoritesLabel = LedgerUICardLabel(String(localized: "收藏的模型"))
    private let favorites = UIStackView()
    private var favoritesShape: [String]?

    init(open: @escaping (LedgerAgentSettingsRoute) -> Void) {
        self.open = open
        super.init(top: 6)
    }

    required init?(coder: NSCoder) { nil }

    override func build() {
        banner.onClose = { [weak self] in self?.banner.show(nil) }
        banner.show(nil)
        add(banner)
        column.setCustomSpacing(6, after: banner)
        current.accessibilityIdentifier = "ledger-agent-current-model"
        let card = LedgerAgentCardSurface(radius: 24)
        current.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(current)
        NSLayoutConstraint.activate([
            current.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            current.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            current.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            current.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        add(card)
        add(LedgerUICardLabel(String(localized: "服务商")))
        let settings = self.settings
        chips.onSelect = { settings.select(provider: $0) }
        add(chips)
        body.axis = .vertical
        add(body)
        add(favoritesLabel)
        favorites.axis = .vertical
        add(favorites)

        keyField.isSecureTextEntry = true
        keyField.autocapitalizationType = .none
        keyField.autocorrectionType = .no
        keyField.font = LedgerUI.font(LedgerType.body)
        keyField.textColor = .ledgerThemed(.ink)
        keyField.accessibilityIdentifier = "ledger-agent-api-key"
        keyField.addAction(UIAction { [weak self] _ in self?.paintSaveKey() }, for: .editingChanged)
        watch(settings.objectWillChange)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keyField.text = ""
        paintSaveKey()
    }

    override func apply() {
        guard isViewLoaded else { return }
        current.set(title: settings.modelTitle, detail: settings.providerTitle)
        (current.trailing.arrangedSubviews.first as? LedgerUIStatusPill)?.set(
            settings.isLocked ? String(localized: "未解锁")
                : settings.isConfigured ? String(localized: "可以使用") : String(localized: "未完成设置"),
            on: settings.isConfigured)
        chips.set(providers: settings.catalog.providers.map { ($0.id, $0.title) }, selected: settings.choice.provider)
        rebuildBody()
        rebuildFavorites()
    }

    /// The part between the chips and the favourites, which changes shape with
    /// the provider: the built-in model, a listed one, or a custom endpoint.
    private func rebuildBody() {
        // A custom endpoint's fields stay while the user types in them; what
        // the typing changes is drawn by the card itself.
        customCard?.apply()
        let shape = [settings.usesBuiltinService ? "builtin" : settings.choice.isCustom ? "custom" : "listed",
                     settings.choice.provider, settings.choice.isCustom ? "" : settings.choice.model,
                     settings.hasKey ? "key" : "", settings.isLocked ? "locked" : "", settings.providerTitle]
        guard shape != self.shape else { return }
        self.shape = shape
        customCard = nil
        for view in body.arrangedSubviews { view.removeFromSuperview() }
        let open = self.open
        if settings.usesBuiltinService {
            if LedgerAssistantAccess.purchasesEnabled {
                body.addArrangedSubview(LedgerUICardLabel(String(localized: "内置模型")))
                let entry = LedgerAgentEntryCard()
                entry.onTap = { open(.unlock) }
                body.addArrangedSubview(entry)
            }
            return
        }
        body.addArrangedSubview(LedgerUICardLabel(String(localized: "模型")))
        if settings.choice.isCustom {
            let card = LedgerAgentCustomCard { open(.picker) }
            customCard = card
            body.addArrangedSubview(card)
        } else {
            let row = LedgerUICardRow(symbol: "cpu", title: settings.modelTitle, detail: settings.choice.model) { open(.picker) }
            row.accessibilityIdentifier = "ledger-agent-model"
            body.addArrangedSubview(LedgerUICard([row]))
        }
        body.addArrangedSubview(LedgerUICardLabel(String(localized: "密钥")))
        body.addArrangedSubview(keyCard())
        if settings.isLocked {
            body.addArrangedSubview(LedgerUICardLabel(String(localized: "解锁")))
            let entry = LedgerAgentEntryCard()
            entry.onTap = { open(.unlock) }
            body.addArrangedSubview(entry)
            let note = LedgerUI.note(String(localized: "自己的 API Key 需要买断或订阅后才能使用。已保存的 Key 会保留在本机，解锁后直接可用。"))
            note.accessibilityIdentifier = "ledger-agent-key-locked"
            body.addArrangedSubview(LedgerUI.notePadded(note))
        }
    }

    /// The provider's key: whether one is saved, a field to set or replace
    /// it, and the way to remove it.
    private func keyCard() -> UIView {
        let settings = self.settings
        let pill = LedgerUIStatusPill(settings.hasKey ? String(localized: "已保存") : String(localized: "未设置"), on: settings.hasKey)
        let text = LedgerUI.stack([
            LedgerUI.label("\(settings.providerTitle) API Key", font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink)),
            LedgerUI.label(settings.hasKey ? String(localized: "已保存在本机钥匙串") : String(localized: "还没有保存"),
                           font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta)),
        ], spacing: 2)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let head = LedgerUI.stack([LedgerUIIconWell(settings.hasKey ? "key.fill" : "key"), text, pill],
                                  axis: .horizontal, spacing: 12, alignment: .center)
        keyField.attributedPlaceholder = NSAttributedString(
            string: settings.hasKey ? String(localized: "替换 API Key") : String(localized: "粘贴 API Key"),
            attributes: [.foregroundColor: UIColor.placeholderText, .font: LedgerUI.font(LedgerType.body)])
        let save = LedgerUI.capsule(String(localized: "保存 API Key"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.page),
                                    fill: .ledgerThemed(.ink), height: 40, horizontal: 12) { [weak self] in
            guard let self else { return }
            do {
                try settings.saveKey(keyField.text ?? "")
                keyField.text = ""
                banner.show(nil)
            } catch { banner.show(error.localizedDescription) }
            paintSaveKey()
        }
        save.accessibilityIdentifier = "ledger-agent-save-key"
        saveKey = save
        paintSaveKey()
        var buttons: [UIView] = [save]
        if settings.hasKey {
            let remove = LedgerUI.capsule(String(localized: "删除 Key"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.expense),
                                          fill: UIColor.ledgerThemed(.expense).withAlphaComponent(0.1), height: 40, horizontal: 18) { [weak self] in
                guard let self else { return }
                do {
                    try settings.removeKey()
                    keyField.text = ""
                    banner.show(nil)
                } catch { banner.show(error.localizedDescription) }
            }
            remove.accessibilityIdentifier = "ledger-agent-remove-key"
            remove.setContentHuggingPriority(.required, for: .horizontal)
            buttons.append(remove)
        }
        return LedgerUICard(padding: 12, [
            LedgerUI.padded(head, UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)),
            LedgerUI.padded(Self.field(nil, keyField), UIEdgeInsets(top: 8, left: 0, bottom: 0, right: 0)),
            LedgerUI.padded(LedgerUI.stack(buttons, axis: .horizontal, spacing: 8), UIEdgeInsets(top: 10, left: 0, bottom: 0, right: 0)),
            LedgerUI.notePadded(LedgerUI.note(String(localized: "每个服务商的 Key 分开存放在本机钥匙串，不随账本导出、备份或 Git 同步。调用费用记在你的模型账户上。"))),
        ])
    }

    private func paintSaveKey() {
        guard let saveKey, var configuration = saveKey.configuration else { return }
        let empty = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        configuration.attributedTitle = AttributedString(String(localized: "保存 API Key"), attributes: AttributeContainer([
            .font: LedgerUI.font(LedgerType.body, .semibold), .foregroundColor: empty ? UIColor.ledgerThemed(.meta) : .ledgerThemed(.page),
        ]))
        configuration.background.backgroundColor = empty ? LedgerUIPalette.well : .ledgerThemed(.ink)
        saveKey.configuration = configuration
        // Not `isEnabled`: the plain style would grey the title its own way.
        saveKey.isUserInteractionEnabled = !empty
        saveKey.accessibilityTraits = empty ? [.button, .notEnabled] : .button
    }

    /// Starred models; a tap switches to one, a long press moves or removes it.
    private func rebuildFavorites() {
        let current = LedgerAgentSettings.identity(settings.choice)
        let shape = settings.favorites.map { $0.id + ($0.id == current ? "*" : "") }
        favoritesLabel.setTrailing(settings.favorites.isEmpty ? nil : String(localized: "长按调整或删除"))
        guard shape != favoritesShape else { return }
        favoritesShape = shape
        for view in favorites.arrangedSubviews { view.removeFromSuperview() }
        guard !settings.favorites.isEmpty else {
            let well = LedgerUIWell(radius: 20)
            let text = LedgerUI.label(String(localized: "在模型列表里点星标收藏，聊天页就能一键切换。"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            text.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(text)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 16),
                text.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -16),
                text.topAnchor.constraint(equalTo: well.topAnchor, constant: 16),
                text.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -16),
            ])
            favorites.addArrangedSubview(well)
            return
        }
        let settings = self.settings
        var rows: [UIView] = settings.favorites.enumerated().map { index, favorite in
            let selected = favorite.id == current
            let check = LedgerUI.symbol("checkmark", size: 13, weight: .semibold, color: .ledgerThemed(.ink))
            check.isHidden = !selected
            let row = LedgerUICardRow(symbol: selected ? "star.fill" : "star", title: favorite.title,
                                      detail: settings.providerTitle(for: favorite.choice.provider) + " · " + favorite.choice.model,
                                      trailing: [check]) { settings.select(favorite: favorite) }
            row.isSelectedRow = selected
            row.contextMenu = UIContextMenuInteraction(delegate: LedgerAgentMenuSource.shared.retain(row) {
                var actions: [UIMenuElement] = []
                if index > 0 {
                    actions.append(UIAction(title: String(localized: "前移"), image: UIImage(systemName: "arrow.up")) { _ in
                        settings.moveFavorites(from: [index], to: index - 1)
                    })
                }
                if index < settings.favorites.count - 1 {
                    actions.append(UIAction(title: String(localized: "后移"), image: UIImage(systemName: "arrow.down")) { _ in
                        settings.moveFavorites(from: [index], to: index + 2)
                    })
                }
                actions.append(UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    settings.removeFavorites(at: [index])
                })
                return UIMenu(children: actions)
            })
            return row
        }
        rows.append(LedgerUI.notePadded(LedgerUI.note(String(localized: "最多 \(LedgerAgentSettings.favoriteLimit) 个，各自用对应服务商的 Key。"))))
        favorites.addArrangedSubview(LedgerUICard(rows))
    }

    /// A text field on a well inside a card, with an optional caption above.
    static func field(_ title: String?, _ field: UITextField) -> UIView {
        let well = LedgerUIWell(color: LedgerUIPalette.well, radius: 12)
        field.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -12),
            field.topAnchor.constraint(equalTo: well.topAnchor),
            field.bottomAnchor.constraint(equalTo: well.bottomAnchor),
            well.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        guard let title else { return well }
        let caption = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        return LedgerUI.stack([LedgerUI.padded(caption, UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)), well], spacing: 6)
    }

    static func textField(_ text: String, placeholder: String, mono: Bool) -> UITextField {
        let field = UITextField()
        field.text = text
        field.font = mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body)
        field.textColor = .ledgerThemed(.ink)
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: UIColor.placeholderText, .font: mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body),
        ])
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        return field
    }
}

/// A custom endpoint: its protocol, base URL and model id, and the way to
/// the service's own list once it can be read.
@MainActor
private final class LedgerAgentCustomCard: UIView {
    private let settings = LedgerAgentSettings.shared
    private let api = LedgerUISegments<LedgerAgentModelChoice.CustomEndpoint.API>(title: \.shortTitle,
                                                                                 identifier: { "ledger-agent-custom-api-\($0.rawValue)" })
    private let url: UITextField
    private let model: UITextField
    private let list: LedgerUICardRow
    private let note = LedgerUI.note("")

    init(onList: @escaping () -> Void) {
        let settings = LedgerAgentSettings.shared
        url = LedgerAgentModelSettingsController.textField(settings.choice.custom?.baseURL ?? "",
                                                           placeholder: "https://api.example.com/v1", mono: true)
        model = LedgerAgentModelSettingsController.textField(settings.choice.model, placeholder: String(localized: "模型 ID"), mono: true)
        list = LedgerUICardRow(symbol: "list.bullet", title: String(localized: "从服务拉取模型列表"), onTap: onList)
        super.init(frame: .zero)
        api.onSelect = { settings.setCustom(api: $0) }
        api.accessibilityIdentifier = "ledger-agent-custom-api"
        url.keyboardType = .URL
        url.accessibilityIdentifier = "ledger-agent-custom-url"
        url.addAction(UIAction { [weak url] _ in settings.setCustom(baseURL: url?.text ?? "") }, for: .editingChanged)
        model.accessibilityIdentifier = "ledger-agent-custom-model"
        model.addAction(UIAction { [weak model] _ in settings.select(model: model?.text ?? "") }, for: .editingChanged)
        list.accessibilityIdentifier = "ledger-agent-custom-list"
        let card = LedgerUICard(padding: 12, [
            api,
            LedgerUI.padded(LedgerAgentModelSettingsController.field("Base URL", url), UIEdgeInsets(top: 8, left: 0, bottom: 0, right: 0)),
            LedgerAgentModelSettingsController.field(String(localized: "模型 ID"), model),
            list,
            LedgerUI.notePadded(note),
        ])
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        apply()
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        let custom = settings.choice.custom
        api.set(options: LedgerAgentModelChoice.CustomEndpoint.API.allCases, selection: custom?.api ?? .openAICompletions)
        if !url.isFirstResponder, url.text != custom?.baseURL ?? "" { url.text = custom?.baseURL ?? "" }
        if !model.isFirstResponder, model.text != settings.choice.model { model.text = settings.choice.model }
        list.isHidden = !(settings.hasKey && custom?.isValid == true)
        let invalid = !(custom?.baseURL ?? "").isEmpty && custom?.isValid != true
        LedgerUI.set(note, invalid ? String(localized: "Base URL 需要是 http(s) 地址，不能带账号密码或查询参数。")
            : String(localized: "兼容这三种协议的服务都可以用，比如自建网关、OneAPI、Ollama、vLLM。Base URL 填到 /v1 为止，Anthropic 协议也一样。模型需要支持工具调用。"),
            font: LedgerUI.font(LedgerType.note), color: invalid ? .ledgerThemed(.expense) : .ledgerThemed(.meta))
    }
}

/// Every provider as a chip, in a row that scrolls past the page's margins;
/// the chosen one is filled with ink.
@MainActor
private final class LedgerAgentProviderChips: UIView {
    private let scroll = UIScrollView()
    private let row = UIStackView()
    private var providers: [(id: String, title: String)] = []
    private var chips: [UIButton] = []
    private var selected: String?
    var onSelect: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        row.axis = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        accessibilityIdentifier = "ledger-agent-provider"
        // The row runs to the screen's edges; its chips start at the margin.
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -4),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityElements: [Any]? {
        get { chips }
        set {}
    }

    func set(providers: [(String, String)], selected: String) {
        let incoming = providers.map { (id: $0.0, title: $0.1) }
        if incoming.map(\.id) != self.providers.map(\.id) {
            self.providers = incoming
            for chip in chips { chip.removeFromSuperview() }
            chips = incoming.map { provider in
                let chip = LedgerAgentProviderChip(type: .custom)
                chip.layer.cornerCurve = .continuous
                chip.layer.cornerRadius = 18
                chip.layer.shadowColor = UIColor.black.cgColor
                chip.layer.shadowRadius = 2
                chip.layer.shadowOffset = CGSize(width: 0, height: 2)
                chip.accessibilityIdentifier = "ledger-agent-provider-\(provider.id)"
                chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
                chip.addAction(UIAction { [weak self] _ in self?.onSelect?(provider.id) }, for: .touchUpInside)
                row.addArrangedSubview(chip)
                return chip
            }
            self.selected = nil
        }
        guard selected != self.selected else { return }
        self.selected = selected
        UIView.animate(withDuration: 0.2) {
            for (provider, chip) in zip(self.providers, self.chips) {
                let on = provider.id == selected
                chip.setAttributedTitle(NSAttributedString(string: provider.title, attributes: [
                    .font: LedgerUI.font(LedgerType.body, on ? .semibold : .medium),
                    .foregroundColor: on ? UIColor.ledgerThemed(.page) : .ledgerThemed(.ink),
                ]), for: .normal)
                chip.backgroundColor = on ? .ledgerThemed(.ink) : LedgerUIPalette.surface
                chip.layer.shadowOpacity = on || self.traitCollection.userInterfaceStyle == .dark ? 0 : 0.04
                chip.accessibilityTraits = on ? [.button, .selected] : .button
            }
        }
    }
}

/// A provider's capsule: its title 14pt in from either end.
private final class LedgerAgentProviderChip: UIButton {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 28, height: size.height)
    }
}

/// Context menus for rows made in a loop: each row's menu, kept while the
/// row is alive.
@MainActor
final class LedgerAgentMenuSource: NSObject, UIContextMenuInteractionDelegate {
    static let shared = LedgerAgentMenuSource()
    private var menus = NSMapTable<UIView, Box>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    private final class Box {
        let make: () -> UIMenu
        init(_ make: @escaping () -> UIMenu) { self.make = make }
    }

    /// The delegate for `view`'s interaction, making `menu` at each press.
    func retain(_ view: UIView, menu: @escaping () -> UIMenu) -> LedgerAgentMenuSource {
        menus.setObject(Box(menu), forKey: view)
        return self
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        var view = interaction.view
        while let current = view, menus.object(forKey: current) == nil { view = current.superview }
        guard let view, let box = menus.object(forKey: view) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in box.make() })
    }
}

extension LedgerAgentModelChoice.CustomEndpoint.API {
    /// The protocol's name short enough for a three-way segment.
    var shortTitle: String {
        switch self {
        case .openAICompletions: "Chat"
        case .openAIResponses: "Responses"
        case .anthropicMessages: "Anthropic"
        }
    }
}
#endif
