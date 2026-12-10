#if os(iOS)
import SwiftUI

/// 助手设置 — which model answers, how much it may do on its own, what it
/// remembers, and what it can use. One short list: every row says its current
/// value and opens its own page, so nothing needs a paragraph under it.
struct LedgerAgentSettingsView: View {
    /// AI 开账 opens this before a ledger exists. Only the model and key page
    /// applies then, so that page is the whole sheet.
    var modelOnly = false

    var body: some View {
        if modelOnly {
            LedgerAgentModelSettingsView()
        } else {
            LedgerAgentSettingsRoot()
        }
    }
}

/// The settings list itself: the model and its thinking effort, 写入账本,
/// 记忆, 建议, 能力, and the page for what rarely changes.
private struct LedgerAgentSettingsRoot: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @ObservedObject private var skills = LedgerAgentSkillSettings.shared
    @ObservedObject private var sync = LedgerAgentCloudSync.shared
    @EnvironmentObject private var session: LedgerSession
    @AppStorage(LedgerAgentStepsDisplay.storageKey) private var stepsDisplay = LedgerAgentStepsDisplay.standard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if LedgerAssistantAccess.purchasesEnabled {
                    LedgerAssistantEntryLink().padding(.top, 6)
                    modelCard.padding(.top, 14)
                } else {
                    modelCard.padding(.top, 6)
                }
                LedgerCardLabel(text: String(localized: "写入账本"))
                writePolicyChoices
                LedgerCardLabel(text: String(localized: "对话显示"))
                LedgerCard(padding: 12) {
                    LedgerCardSegments(options: LedgerAgentStepsDisplay.allCases, selection: $stepsDisplay, title: \.title,
                                       identifier: { "ledger-agent-steps-\($0.rawValue)" })
                    Text(stepsDisplay.detail).agentSettingsNote()
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ledger-agent-steps-display")
                LedgerCardLabel(text: String(localized: "记忆与记录"))
                memoryTiles
                LedgerCardLabel(text: String(localized: "建议"))
                LedgerCard {
                    toggleRow("wand.and.stars", String(localized: "智能建议"), String(localized: "回顾、预测下一句、给对话起名"),
                              isOn: Binding(get: { settings.assists }, set: { settings.setAssists($0) }), identifier: "ledger-agent-assists")
                    toggleRow("bubble.left", String(localized: "推荐问题"), String(localized: "空白对话里的「试试」"),
                              isOn: Binding(get: { settings.suggestions }, set: { settings.setSuggestions($0) }), identifier: "ledger-agent-suggestions")
                }
                LedgerCardLabel(text: String(localized: "能力"))
                capabilities
                LedgerCardLabel(text: String(localized: "数据授权"))
                consentCard
                NavigationLink { LedgerAgentAdvancedSettingsView() } label: {
                    HStack(spacing: 6) {
                        Text("高级设置").balancedFont(size: 14)
                        LedgerCardChevron()
                    }
                    .foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .navigationLinkIndicatorVisibility(.hidden)
                .padding(.top, 14)
                .accessibilityIdentifier("ledger-agent-advanced")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .font(.subheadline)
        .navigationTitle("助手设置")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .accessibilityIdentifier("ledger-agent-settings-list")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
    }

    /// The model, which opens 模型与密钥, and its thinking effort right under it.
    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink { LedgerAgentModelSettingsView() } label: {
                HStack(spacing: 12) {
                    LedgerIconWell(systemImage: "sparkles", size: 44, inverted: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.modelTitle).balancedFont(size: 17, weight: .semibold).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                        Text(modelDetail).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LedgerCardChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("ledger-agent-settings-model")
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("思考强度").foregroundStyle(BalancedPalette.meta)
                    Spacer(minLength: 8)
                    if let hint = settings.effectiveThinking.hint {
                        Text(hint).foregroundStyle(BalancedPalette.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                .balancedFont(size: 12.5)
                .padding(.horizontal, 2)
                LedgerCardSegments(options: settings.supportedThinking,
                                   selection: Binding(get: { settings.effectiveThinking }, set: { settings.select(thinking: $0) }),
                                   title: \.title, identifier: { "ledger-agent-thinking-\($0.rawValue)" })
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ledger-agent-thinking")
        }
        .padding(16)
        .ledgerCardSurface(cornerRadius: 24)
    }

    private var modelDetail: String {
        if settings.isLocked { return settings.providerTitle + " · " + String(localized: "未解锁") }
        return settings.isConfigured ? settings.providerTitle : settings.providerTitle + " · " + String(localized: "未完成设置")
    }

    /// 写入账本: each choice says what it means, so none needs a footer.
    private var writePolicyChoices: some View {
        VStack(spacing: 8) {
            ForEach(LedgerAgentWritePolicy.allCases) { policy in
                let selected = settings.writePolicy == policy
                Button { withLedgerAnimation(LedgerMotion.segment) { settings.setWritePolicy(policy) } } label: {
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            Circle().fill(selected ? BalancedPalette.ink : LedgerCardPalette.well)
                            if selected { Circle().fill(BalancedPalette.page).frame(width: 8, height: 8) }
                        }
                        .frame(width: 20, height: 20)
                        .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(policy.title).balancedFont(size: 15, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                                if policy == .tiered { LedgerStatusPill(text: String(localized: "推荐"), on: true) }
                            }
                            Text(policy.detail).balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(14)
                    .ledgerCardSurface(cornerRadius: 18)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(selected ? BalancedPalette.ink : .clear, lineWidth: 2)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("ledger-agent-write-policy-\(policy.rawValue)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-agent-write-policy")
    }

    private var memoryTiles: some View {
        let on = String(localized: "已开启"), off = String(localized: "已关闭")
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
            NavigationLink { LedgerAgentMemoryView() } label: {
                LedgerCardTile(systemImage: "brain", title: String(localized: "记忆"), detail: String(localized: "助手记住的偏好")) {
                    LedgerStatusPill(text: settings.usesMemory ? on : off, on: settings.usesMemory)
                }
            }
            .buttonStyle(LedgerCardPressStyle(cornerRadius: 20, pressedFill: LedgerCardPalette.pressed.opacity(0.5)))
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("ledger-agent-memory")
            // The sync page names the user's other ledgers; 演示模式 hides it.
            if !session.isDemoMode {
                NavigationLink { LedgerAgentSyncView() } label: {
                    LedgerCardTile(systemImage: "icloud", title: String(localized: "iCloud 同步"), detail: String(localized: "删掉 App 也能找回")) {
                        LedgerStatusPill(text: sync.isOn ? on : off, on: sync.isOn)
                    }
                }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: 20, pressedFill: LedgerCardPalette.pressed.opacity(0.5)))
                .navigationLinkIndicatorVisibility(.hidden)
                .accessibilityIdentifier("ledger-agent-sync")
            }
        }
    }

    private func toggleRow(_ icon: String, _ title: String, _ detail: String, isOn: Binding<Bool>, identifier: String) -> some View {
        LedgerCardRow(systemImage: icon, title: title, detail: detail) {
            Toggle(title, isOn: isOn).labelsHidden().tint(BalancedPalette.ink)
                .accessibilityIdentifier(identifier)
        }
    }

    private var capabilities: some View {
        LedgerCard {
            NavigationLink { LedgerAgentSkillsView() } label: {
                LedgerCardRow(systemImage: "book.closed", title: String(localized: "技能"),
                              detail: String(localized: "写在账本 skills/ 里，随 Git 同步")) {
                    if let text = skillsValue { Text(text).balancedFont(size: 13).foregroundStyle(BalancedPalette.meta).lineLimit(1) }
                    LedgerCardChevron()
                }
            }
            .buttonStyle(LedgerCardPressStyle())
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("ledger-agent-skills")
            NavigationLink { LedgerAgentToolsView() } label: {
                LedgerCardRow(systemImage: "wrench.and.screwdriver", title: String(localized: "可用工具"),
                              detail: String(localized: "读写账本、查询、计算"))
            }
            .buttonStyle(LedgerCardPressStyle())
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("ledger-agent-tools")
            if LedgerLinuxMachine.engineAvailable {
                let linuxOn = LedgerLinuxMachine.isEnabled
                NavigationLink { LedgerLinuxSettingsView() } label: {
                    LedgerCardRow(systemImage: "terminal", title: String(localized: "内置 Linux"), detail: String(localized: "让助手运行脚本")) {
                        LedgerStatusPill(text: linuxOn ? String(localized: "已开启") : String(localized: "已关闭"), on: linuxOn)
                        LedgerCardChevron()
                    }
                }
                .buttonStyle(LedgerCardPressStyle())
                .navigationLinkIndicatorVisibility(.hidden)
                .accessibilityIdentifier("ledger-agent-linux")
            }
        }
    }

    /// Who the conversation goes to, and the way to take that back.
    private var consentCard: some View {
        HStack(spacing: 12) {
            LedgerIconWell(systemImage: "checkmark.shield")
            VStack(alignment: .leading, spacing: 2) {
                if settings.hasAIConsent {
                    Text("发送对话给 \(settings.consentRecipient)").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text("撤回后再次同意前不会发送任何内容").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                } else {
                    Text("还没有同意发送对话").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text("下次提问前会先问你").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if settings.hasAIConsent {
                Button("撤回", role: .destructive) { settings.revokeAIConsent() }
                    .balancedFont(size: 13, weight: .medium)
                    .foregroundStyle(BalancedPalette.expense)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(BalancedPalette.expense.opacity(0.1), in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityLabel("撤回授权")
                    .accessibilityIdentifier("ai-consent-revoke")
            }
        }
        .padding(14)
        .ledgerCardSurface(cornerRadius: 20)
    }

    /// What the 技能 row says on the right. The catalog itself takes a read of
    /// the ledger, so the list keeps only the part this device decided.
    private var skillsValue: String? {
        let off = skills.disabled.count
        return off == 0 ? nil : String(localized: "\(off) 个已关闭")
    }
}

/// 模型与密钥 — provider, model or custom endpoint, the Keychain key, and the
/// starred models. Also the whole sheet AI 开账 opens, since it has no ledger
/// to write into yet.
private struct LedgerAgentModelSettingsView: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let error { StatusBanner(message: error) { self.error = nil }.padding(.top, 6) }
                currentCard.padding(.top, 6)
                LedgerCardLabel(text: String(localized: "服务商"))
                providerChips
                if settings.usesBuiltinService {
                    if LedgerAssistantAccess.purchasesEnabled {
                        LedgerCardLabel(text: String(localized: "内置模型"))
                        LedgerAssistantEntryLink()
                    }
                } else {
                    LedgerCardLabel(text: String(localized: "模型"))
                    if settings.choice.isCustom { customCard } else { modelCard }
                    LedgerCardLabel(text: String(localized: "密钥"))
                    keyCard
                    if settings.isLocked {
                        LedgerCardLabel(text: String(localized: "解锁"))
                        LedgerAssistantEntryLink()
                        Text("自己的 API Key 需要买断或订阅后才能使用。已保存的 Key 会保留在本机，解锁后直接可用。")
                            .agentSettingsNote()
                            .accessibilityIdentifier("ledger-agent-key-locked")
                    }
                }
                LedgerCardLabel(text: String(localized: "收藏的模型"),
                                trailing: settings.favorites.isEmpty ? nil : String(localized: "长按调整或删除"))
                favoritesCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .font(.subheadline)
        .navigationTitle("模型与密钥")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
        .onDisappear { key = "" }
    }

    /// The model answering now, and whether it is ready to.
    private var currentCard: some View {
        HStack(spacing: 12) {
            LedgerIconWell(systemImage: "sparkles", size: 44, inverted: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.modelTitle).balancedFont(size: 17, weight: .semibold).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                Text(settings.providerTitle).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LedgerStatusPill(text: settings.isLocked ? String(localized: "未解锁")
                                : settings.isConfigured ? String(localized: "可以使用") : String(localized: "未完成设置"),
                             on: settings.isConfigured)
        }
        .padding(16)
        .ledgerCardSurface(cornerRadius: 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ledger-agent-current-model")
    }

    /// Every provider as a chip; the chosen one is filled with ink.
    private var providerChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(settings.catalog.providers) { provider in
                    let selected = provider.id == settings.choice.provider
                    Button {
                        withLedgerAnimation(LedgerMotion.segment) { settings.select(provider: provider.id) }
                    } label: {
                        Text(provider.title)
                            .balancedFont(size: 14, weight: selected ? .semibold : .medium)
                            .foregroundStyle(selected ? BalancedPalette.page : BalancedPalette.ink)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background {
                                if selected {
                                    Capsule().fill(BalancedPalette.ink)
                                } else {
                                    Capsule().fill(LedgerCardPalette.surface)
                                        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("ledger-agent-provider-\(provider.id)")
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-agent-provider")
    }

    private var modelCard: some View {
        LedgerCard {
            NavigationLink { LedgerAgentModelPicker() } label: {
                LedgerCardRow(systemImage: "cpu", title: settings.modelTitle, detail: settings.choice.model)
            }
            .buttonStyle(LedgerCardPressStyle())
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("ledger-agent-model")
        }
    }

    /// A custom endpoint: its protocol, base URL and model id.
    private var customCard: some View {
        let invalid = !(settings.choice.custom?.baseURL ?? "").isEmpty && settings.choice.custom?.isValid != true
        return LedgerCard(padding: 12) {
            LedgerCardSegments(options: LedgerAgentModelChoice.CustomEndpoint.API.allCases,
                               selection: Binding(get: { settings.choice.custom?.api ?? .openAICompletions },
                                                  set: { settings.setCustom(api: $0) }),
                               title: \.shortTitle, identifier: { "ledger-agent-custom-api-\($0.rawValue)" })
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ledger-agent-custom-api")
            AgentSettingsField(title: "Base URL") {
                TextField("Base URL", text: Binding(get: { settings.choice.custom?.baseURL ?? "" },
                                                    set: { settings.setCustom(baseURL: $0) }),
                          prompt: Text(verbatim: "https://api.example.com/v1"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .balancedMono(size: 13)
                    .accessibilityIdentifier("ledger-agent-custom-url")
            }
            .padding(.top, 8)
            AgentSettingsField(title: String(localized: "模型 ID")) {
                TextField("模型 ID", text: Binding(get: { settings.choice.model }, set: { settings.select(model: $0) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .balancedMono(size: 13)
                    .accessibilityIdentifier("ledger-agent-custom-model")
            }
            if settings.hasKey, settings.choice.custom?.isValid == true {
                NavigationLink { LedgerAgentModelPicker() } label: {
                    LedgerCardRow(systemImage: "list.bullet", title: String(localized: "从服务拉取模型列表"))
                }
                .buttonStyle(LedgerCardPressStyle())
                .navigationLinkIndicatorVisibility(.hidden)
                .accessibilityIdentifier("ledger-agent-custom-list")
            }
            Text(invalid ? "Base URL 需要是 http(s) 地址，不能带账号密码或查询参数。"
                         : "兼容这三种协议的服务都可以用，比如自建网关、OneAPI、Ollama、vLLM。Base URL 填到 /v1 为止，Anthropic 协议也一样。模型需要支持工具调用。")
                .agentSettingsNote(invalid ? BalancedPalette.expense : BalancedPalette.meta)
        }
    }

    /// The provider's key: whether one is saved, a field to set or replace
    /// it, and the way to remove it.
    private var keyCard: some View {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return LedgerCard(padding: 12) {
            HStack(spacing: 12) {
                LedgerIconWell(systemImage: settings.hasKey ? "key.fill" : "key")
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(settings.providerTitle) API Key").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text(settings.hasKey ? "已保存在本机钥匙串" : "还没有保存").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LedgerStatusPill(text: settings.hasKey ? String(localized: "已保存") : String(localized: "未设置"), on: settings.hasKey)
            }
            .padding(.horizontal, 2)
            AgentSettingsField(title: nil) {
                SecureField(settings.hasKey ? "替换 API Key" : "粘贴 API Key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("ledger-agent-api-key")
            }
            .padding(.top, 8)
            HStack(spacing: 8) {
                Button {
                    do { try settings.saveKey(key); key = ""; error = nil }
                    catch { self.error = error.localizedDescription }
                } label: {
                    Text("保存 API Key").balancedFont(size: 14, weight: .semibold)
                        .foregroundStyle(trimmed.isEmpty ? BalancedPalette.meta : BalancedPalette.page)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(trimmed.isEmpty ? LedgerCardPalette.well : BalancedPalette.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(trimmed.isEmpty)
                .accessibilityIdentifier("ledger-agent-save-key")
                if settings.hasKey {
                    Button(role: .destructive) {
                        do { try settings.removeKey(); key = ""; error = nil }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        Text("删除 Key").balancedFont(size: 14, weight: .medium)
                            .foregroundStyle(BalancedPalette.expense)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 40)
                            .background(BalancedPalette.expense.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ledger-agent-remove-key")
                }
            }
            .padding(.top, 10)
            Text("每个服务商的 Key 分开存放在本机钥匙串，不随账本导出、备份或 Git 同步。调用费用记在你的模型账户上。")
                .agentSettingsNote()
        }
    }

    /// Starred models; a tap switches to one, a long press moves or removes it.
    @ViewBuilder private var favoritesCard: some View {
        if settings.favorites.isEmpty {
            Text("在模型列表里点星标收藏，聊天页就能一键切换。")
                .balancedFont(size: 13)
                .foregroundStyle(BalancedPalette.meta)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            LedgerCard {
                ForEach(Array(settings.favorites.enumerated()), id: \.element.id) { index, favorite in
                    let current = favorite.id == LedgerAgentSettings.identity(settings.choice)
                    Button { settings.select(favorite: favorite) } label: {
                        LedgerCardRow(systemImage: current ? "star.fill" : "star", title: favorite.title,
                                      detail: settings.providerTitle(for: favorite.choice.provider) + " · " + favorite.choice.model) {
                            if current {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(BalancedPalette.ink)
                            }
                        }
                    }
                    .buttonStyle(LedgerCardPressStyle())
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .contextMenu {
                        if index > 0 {
                            Button { settings.moveFavorites(from: [index], to: index - 1) } label: { Label("前移", systemImage: "arrow.up") }
                        }
                        if index < settings.favorites.count - 1 {
                            Button { settings.moveFavorites(from: [index], to: index + 2) } label: { Label("后移", systemImage: "arrow.down") }
                        }
                        Button(role: .destructive) { settings.removeFavorites(at: [index]) } label: { Label("删除", systemImage: "trash") }
                    }
                }
                Text("最多 \(LedgerAgentSettings.favoriteLimit) 个，各自用对应服务商的 Key。").agentSettingsNote()
            }
        }
    }
}

/// A text field on a well inside a card, with an optional caption above.
private struct AgentSettingsField<Field: View>: View {
    let title: String?
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).padding(.horizontal, 4)
            }
            field
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private extension LedgerAgentModelChoice.CustomEndpoint.API {
    /// The protocol's name short enough for a three-way segment.
    var shortTitle: String {
        switch self {
        case .openAICompletions: "Chat"
        case .openAIResponses: "Responses"
        case .anthropicMessages: "Anthropic"
        }
    }
}

/// 可用工具 — the tools the assistant can call, grouped by what they do. The
/// names are the core's own, so a user reading a step can match it here.
private struct LedgerAgentToolsView: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared

    var body: some View {
        List {
            Section {
                tool(String(localized: "汇总与搜索流水"), "get_ledger_summary · search_transactions")
                tool(String(localized: "BQL 查询"), "run_bql · validate_bql · get_bql_capabilities")
                tool(String(localized: "账户"), "get_accounts")
                tool(String(localized: "向你提问（选项卡）"), "ask_user")
                tool(String(localized: "改账（只改草稿）"),
                     "list_files · grep_files · read_file · edit_file · write_file · copy_file · move_file · delete_file · draft_changes · bean_check")
                if settings.usesMemory { tool(String(localized: "记忆"), "read_memory · edit_memory · write_memory") }
                tool(String(localized: "附件"),
                     "list_attachments · read_attachment · reconcile_attachment · view_attachment_image · save_attachment")
                tool(String(localized: "历史对话"), "list_saved_conversations · read_saved_conversation")
                if LedgerLinuxMachine.engineAvailable && LedgerLinuxMachine.isEnabled {
                    tool(String(localized: "内置 Linux（在草稿里跑命令）"), "bash")
                }
            } footer: {
                Text("查询工具只读账本。改账工具只改一份私有草稿，改动按「写入账本」的设置通过校验后写入。附件工具在对话附了文件时才有，看图需要模型支持图片。")
            }
        }
        .font(.subheadline)
        .navigationTitle("可用工具")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }

    private func tool(_ title: String, _ names: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(names).balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta)
        }
    }
}

/// 高级 — the background toggle and what a turn sends. Both are set once and
/// then left alone, so they are a page rather than rows on the first screen.
private struct LedgerAgentAdvancedSettingsView: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared

    var body: some View {
        List {
            Section {
                Toggle("后台保持运行", isOn: Binding(get: { settings.keepsAwake }, set: { settings.setKeepsAwake($0) }))
                    .accessibilityIdentifier("ledger-agent-keep-awake")
            } header: { Text("后台") } footer: {
                Text("回答期间在后台播放无声音频，锁屏后助手也能做完，不影响你正在听的音乐。关掉后只用系统给的后台时间，较长的回答可能被中断，回到 App 时会自动接着做。")
            }
            Section("发给模型的内容") {
                Text("你的问题、本次对话，以及助手调用工具后得到的结果（例如汇总金额、匹配到的流水）。不会发送整本账本文件，也不会发送 Git 凭据或本机路径。")
            }
        }
        .font(.subheadline)
        .navigationTitle("高级")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

/// 内置 Linux — the switch for the assistant's bash tool, what the unpacked
/// system takes on disk, and a reset for a system a command broke.
private struct LedgerLinuxSettingsView: View {
    @State private var enabled = LedgerLinuxMachine.isEnabled
    @ObservedObject private var installer = LedgerLinuxInstaller.shared
    @State private var usage: Int64?
    @State private var note: String?

    var body: some View {
        List {
            if !installer.isInstalled {
                Section {
                    LedgerLinuxInstallCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            Section {
                NavigationLink { LedgerLinuxTerminalScreen() } label: { Label("终端", systemImage: "terminal") }
                    .accessibilityIdentifier("ledger-linux-terminal")
                NavigationLink { LedgerLinuxFilesView(path: "/root") } label: { Label("文件（/root）", systemImage: "folder") }
                    .accessibilityIdentifier("ledger-linux-files")
                NavigationLink { LedgerLinuxFilesView(path: "/") } label: { Label("整个系统（/）", systemImage: "externaldrive") }
            } header: { Text("使用") }
            Section {
                Toggle("让助手使用内置 Linux", isOn: $enabled)
                    .onChange(of: enabled) { _, on in LedgerLinuxMachine.setEnabled(on) }
                    .accessibilityIdentifier("ledger-agent-linux-toggle")
            } footer: {
                Text("助手可以在 App 内置的 Alpine Linux 里运行命令和 Python 脚本，只能看到本次对话的草稿（挂在 /workspace）。改动和平时一样经过校验才写入账本。命令在手机上模拟运行，比电脑慢得多。")
            }
            Section {
                LabeledContent("占用空间") {
                    if let usage {
                        AgentSettingsValue(text: usage == 0 ? String(localized: "未安装")
                            : ByteCountFormatter.string(fromByteCount: usage, countStyle: .file))
                    } else {
                        ProgressView()
                    }
                }
                Button("重置系统", role: .destructive) {
                    let deferred = LedgerLinuxMachine.shared.reset()
                    installer.refresh()
                    note = deferred ? String(localized: "重新打开 App 后重置。") : String(localized: "已重置，需要时重新下载。")
                    Task { await refreshUsage() }
                }
                .accessibilityIdentifier("ledger-agent-linux-reset")
            } footer: {
                Text(note ?? String(localized: "重置会删除用 apk 装过的软件包和系统里的文件，账本不受影响。"))
            }
        }
        .font(.subheadline)
        .navigationTitle("内置 Linux")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: installer.isInstalled) { await refreshUsage() }
    }

    private func refreshUsage() async {
        usage = await Task.detached { LedgerLinuxMachine.shared.diskUsage() }.value
    }
}

@MainActor private extension Text {
    /// The line under a card's control that says what the choice means.
    func agentSettingsNote(_ color: Color = BalancedPalette.meta) -> some View {
        balancedFont(size: 12).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The current value at the trailing end of a settings row.
private struct AgentSettingsValue: View {
    let text: String

    var body: some View {
        Text(text).foregroundStyle(BalancedPalette.meta)
    }
}

/// The selected provider's models: its own list once fetched with the saved
/// key, else the built-in catalog. Searchable because OpenRouter lists
/// hundreds; a typed id is accepted as is. The star keeps a model for the
/// chat page's switcher.
private struct LedgerAgentModelPicker: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private struct Row: Identifiable {
        let id: String
        let title: String
        let levels: [LedgerAgentThinking]
    }

    private var all: [Row] {
        if let listed = settings.listedModels { return listed.map { .init(id: $0.id, title: $0.title, levels: $0.thinking) } }
        return (settings.catalog.provider(settings.choice.provider)?.models ?? []).map { .init(id: $0.id, title: $0.title, levels: $0.thinking) }
    }

    private var rows: [Row] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter { $0.id.lowercased().contains(needle) || $0.title.lowercased().contains(needle) }
    }

    var body: some View {
        List {
            if let error = settings.listError {
                Section { StatusBanner(message: error) { settings.clearListError() } }
            }
            Section {
                let typed = query.trimmingCharacters(in: .whitespaces)
                if !typed.isEmpty, !rows.contains(where: { $0.id == typed }) {
                    Button { choose(typed) } label: { Text("使用「\(typed)」") }
                }
                ForEach(rows) { row in
                    HStack {
                        Button { choose(row.id) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title).foregroundStyle(BalancedPalette.ink)
                                    Text(row.id).balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta)
                                }
                                Spacer()
                                if row.id == settings.choice.model {
                                    Image(systemName: "checkmark").foregroundStyle(BalancedPalette.ink)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button {
                            settings.toggleFavorite(model: row.id, title: row.title, levels: row.levels)
                        } label: {
                            Image(systemName: settings.isFavorite(model: row.id) ? "star.fill" : "star")
                                .foregroundStyle(settings.isFavorite(model: row.id) ? BalancedPalette.ink : BalancedPalette.meta)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(settings.isFavorite(model: row.id) ? "取消收藏" : "收藏")
                    }
                }
            } header: {
                if settings.listing {
                    Text("正在向 \(settings.providerTitle) 拉取…")
                } else if let listed = settings.listedModels {
                    Text("\(settings.providerTitle) 提供的 \(listed.count) 个模型")
                } else if !settings.choice.isCustom {
                    Text("内置目录")
                }
            } footer: {
                if settings.listedModels == nil, !settings.choice.isCustom {
                    Text("内置目录随 App 更新。点右上角刷新，用已保存的 Key 拉取服务商当前提供的模型。")
                } else if settings.listedModels != nil {
                    Text("目录里没有的模型，思考强度最高给到「高」，不支持时由服务端忽略。")
                }
            }
        }
        .font(.subheadline)
        .searchable(text: $query, prompt: Text("搜索或输入模型 ID"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle(settings.providerTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if settings.listing {
                    ProgressView()
                } else {
                    Button { Task { await settings.refreshModels() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(!settings.hasKey)
                        .accessibilityLabel("拉取模型列表")
                        .accessibilityIdentifier("ledger-agent-refresh-models")
                }
            }
        }
        .task {
            if settings.listedModels == nil, settings.hasKey, settings.choice.isCustom { await settings.refreshModels() }
        }
    }

    private func choose(_ id: String) {
        settings.select(model: id)
        dismiss()
    }
}

/// The efforts the current model accepts. The choice is kept across models;
/// a model without it uses the nearest level, which is the one checked.
private struct LedgerAgentThinkingPicker: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared

    var body: some View {
        List {
            Section {
                ForEach(settings.supportedThinking) { level in
                    Button { settings.select(thinking: level) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(level.title).foregroundStyle(BalancedPalette.ink)
                                if let hint = level.hint {
                                    Text(level == .default ? String(localized: "默认。") + hint : hint)
                                        .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                                }
                            }
                            Spacer()
                            if level == settings.effectiveThinking {
                                Image(systemName: "checkmark").foregroundStyle(BalancedPalette.ink)
                            }
                        }
                    }
                }
            } header: {
                Text("\(settings.modelTitle) 支持")
            } footer: {
                Text(settings.thinkingIsAssumed
                     ? "这个模型是否支持推理无从得知，最高给到「高」；不支持时由服务端忽略。"
                     : "越高越慢、越贵，复杂的批量改动更稳。换到不支持这一档的模型时，自动用最接近的一档。")
            }
        }
        .font(.subheadline)
        .navigationTitle("思考强度")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}
#endif
