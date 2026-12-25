#if os(iOS)
import Combine
import SwiftUI
import UIKit

// The Pilot 设置 pages that are plain lists: 可用工具, 高级, 内置 Linux and the
// model list. A UIKit list (`LedgerUIListController`) under SwiftUI's bar.

struct LedgerUIListRow {
    var configure: (UICollectionViewListCell) -> Void
    var action: (() -> Void)?
}

struct LedgerUIListSection {
    var header: String?
    var footer: String?
    var rows: [LedgerUIListRow]
}

/// A list of sections, drawn again from `sections()` whenever what it
/// watches changes.
@MainActor
class LedgerUIListController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, LedgerUIKitTopInset {
    var swiftUITop: CGFloat = 0 { didSet { if swiftUITop != oldValue { fitTop() } } }
    private let appearance: UICollectionLayoutListConfiguration.Appearance
    private(set) var collection: UICollectionView!
    private var shown: [LedgerUIListSection] = []
    private var watching: Set<AnyCancellable> = []
    private var reloadQueued = false
    private let cell = UICollectionView.CellRegistration<UICollectionViewListCell, IndexPath> { _, _, _ in }
    private var header: UICollectionView.SupplementaryRegistration<UICollectionViewListCell>!
    private var footer: UICollectionView.SupplementaryRegistration<UICollectionViewListCell>!

    init(appearance: UICollectionLayoutListConfiguration.Appearance) {
        self.appearance = appearance
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        var configuration = UICollectionLayoutListConfiguration(appearance: appearance)
        configuration.headerMode = .supplementary
        configuration.footerMode = .supplementary
        if appearance == .plain { configuration.backgroundColor = .ledgerThemed(.page) }
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            var section = configuration
            let model = self?.shown[safe: index]
            section.headerMode = model?.header == nil ? .none : .supplementary
            section.footerMode = model?.footer == nil ? .none : .supplementary
            return NSCollectionLayoutSection.list(using: section, layoutEnvironment: environment)
        }
        collection = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.dataSource = self
        collection.delegate = self
        collection.keyboardDismissMode = .onDrag
        if appearance == .plain { collection.backgroundColor = .ledgerThemed(.page) }
        if #available(iOS 26.0, *) { collection.topEdgeEffect.style = .soft }
        view.backgroundColor = appearance == .plain ? .ledgerThemed(.page) : .systemGroupedBackground
        view.tintColor = .ledgerThemed(.ink)
        view.addSubview(collection)
        header = .init(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            var content = self?.appearance == .plain ? UIListContentConfiguration.plainHeader() : .groupedHeader()
            content.text = self?.shown[safe: index.section]?.header
            content.textProperties.font = LedgerUI.font(self?.appearance == .plain ? LedgerType.body : LedgerType.note)
            content.textProperties.color = .secondaryLabel
            view.contentConfiguration = content
        }
        footer = .init(elementKind: UICollectionView.elementKindSectionFooter) { [weak self] view, _, index in
            var content = self?.appearance == .plain ? UIListContentConfiguration.plainFooter() : .groupedFooter()
            content.text = self?.shown[safe: index.section]?.footer
            if self?.appearance == .plain {
                content.textProperties.font = LedgerUI.font(LedgerType.body)
                content.textProperties.color = .ledgerThemed(.ink)
                content.directionalLayoutMargins.top += 10
                content.directionalLayoutMargins.bottom = max(0, content.directionalLayoutMargins.bottom - 4)
                var background = UIBackgroundConfiguration.listPlainHeaderFooter()
                background.backgroundColor = .systemBackground
                view.backgroundConfiguration = background
            }
            view.contentConfiguration = content
        }
        reload()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitTop()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        var child: UIViewController = self
        while let next = child.parent, !(next is UINavigationController) { child = next }
        if child !== self, let collection { child.setContentScrollView(collection, for: .top) }
    }

    /// What the list shows now.
    func sections() -> [LedgerUIListSection] { [] }

    func watch<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher.sink { [weak self] _ in self?.queueReload() }.store(in: &watching)
    }

    func queueReload() {
        guard !reloadQueued else { return }
        reloadQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.reloadQueued = false
            self?.reload()
        }
    }

    func reload() {
        guard isViewLoaded else { return }
        shown = sections()
        collection.reloadData()
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { shown.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        shown[section].rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueConfiguredReusableCell(using: self.cell, for: indexPath, item: indexPath)
        cell.accessories = []
        cell.accessibilityIdentifier = nil
        cell.accessibilityTraits = .none
        if appearance == .plain {
            var background = UIBackgroundConfiguration.listPlainCell()
            background.backgroundColor = .systemBackground
            cell.backgroundConfiguration = background
        } else {
            cell.backgroundConfiguration = nil
        }
        shown[indexPath.section].rows[indexPath.item].configure(cell)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        collectionView.dequeueConfiguredReusableSupplementary(
            using: kind == UICollectionView.elementKindSectionHeader ? header : footer, for: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        shown[indexPath.section].rows[indexPath.item].action != nil
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        shown[indexPath.section].rows[indexPath.item].action?()
    }

    // MARK: Rows

    /// A line of text over a line of detail.
    static func text(_ title: String, detail: String? = nil, mono: Bool = true, titleColor: UIColor = .ledgerThemed(.ink),
                     action: (() -> Void)? = nil, accessories: [UICellAccessory] = [],
                     identifier: String? = nil) -> LedgerUIListRow {
        LedgerUIListRow(configure: { cell in
            var content = UIListContentConfiguration.subtitleCell()
            content.text = title
            content.textProperties.font = LedgerUI.font(LedgerType.body)
            content.textProperties.color = titleColor
            content.secondaryText = detail
            content.secondaryTextProperties.font = mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.note)
            content.secondaryTextProperties.color = .ledgerThemed(.meta)
            content.textToSecondaryTextVerticalPadding = mono ? 3 : 2
            cell.contentConfiguration = content
            cell.accessories = accessories
            cell.accessibilityIdentifier = identifier
            cell.accessibilityTraits = action == nil ? .staticText : .button
        }, action: action)
    }

    /// A row with a switch at its end.
    static func toggle(_ title: String, on: Bool, identifier: String, changed: @escaping (Bool) -> Void) -> LedgerUIListRow {
        LedgerUIListRow(configure: { cell in
            var content = UIListContentConfiguration.cell()
            content.text = title
            content.textProperties.font = LedgerUI.font(LedgerType.body)
            content.textProperties.color = .ledgerThemed(.ink)
            cell.contentConfiguration = content
            let toggle = LedgerUI.toggle(on, identifier: identifier, label: title, changed: changed)
            cell.accessories = [.customView(configuration: .init(customView: toggle, placement: .trailing(), reservedLayoutWidth: .actual))]
        }, action: nil)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - 可用工具

struct LedgerAgentToolsPage: View {
    var body: some View {
        LedgerUIKitPage { LedgerAgentToolsController() }
            .ledgerUIKitPageChrome(String(localized: "可用工具"))
    }
}

/// 可用工具 — the tools the assistant can call, grouped by what they do. The
/// names are the core's own, so a user reading a step can match it here.
@MainActor
private final class LedgerAgentToolsController: LedgerUIListController {
    init() { super.init(appearance: .plain) }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        watch(LedgerAgentSettings.shared.objectWillChange)
    }

    override func sections() -> [LedgerUIListSection] {
        var rows: [(String, String)] = [
            (String(localized: "汇总与搜索流水"), "get_ledger_summary · search_transactions"),
            (String(localized: "BQL 查询"), "run_bql · validate_bql · get_bql_capabilities"),
            (String(localized: "账户"), "get_accounts"),
            (String(localized: "账本体检"), "check_ledger"),
            (String(localized: "预算、周期记账和价格"),
             "get_budget · set_budget · get_recurring · set_recurring · delete_recurring · record_recurring · get_prices · set_price"),
            (String(localized: "向你提问（选项卡）"), "ask_user"),
            (String(localized: "改账（只改草稿）"),
             "list_files · grep_files · read_file · edit_file · write_file · copy_file · move_file · delete_file · draft_changes · bean_check"),
        ]
        if LedgerAgentSettings.shared.usesMemory { rows.append((String(localized: "记忆"), "read_memory · edit_memory · write_memory")) }
        rows.append((String(localized: "附件"),
                     "list_attachments · read_attachment · reconcile_attachment · view_attachment_image · save_attachment"))
        rows.append((String(localized: "历史对话"), "list_saved_conversations · read_saved_conversation"))
        if LedgerLinuxMachine.engineAvailable && LedgerLinuxMachine.isEnabled {
            rows.append((String(localized: "内置 Linux（在草稿里跑命令）"), "bash"))
        }
        return [LedgerUIListSection(
            header: nil,
            footer: String(localized: "查询工具只读账本。改账工具只改一份私有草稿，改动按「写入账本」的设置通过校验后写入。附件工具在对话附了文件时才有，看图需要模型支持图片。"),
            rows: rows.map { Self.text($0.0, detail: $0.1) })]
    }
}

// MARK: - 高级

struct LedgerAgentAdvancedPage: View {
    var body: some View {
        LedgerUIKitPage { LedgerAgentAdvancedController() }
            .ledgerUIKitPageChrome(String(localized: "高级"))
    }
}

/// 高级 — the background toggle and what a turn sends. Both are set once and
/// then left alone, so they are a page rather than rows on the first screen.
@MainActor
private final class LedgerAgentAdvancedController: LedgerUIListController {
    init() { super.init(appearance: .plain) }
    required init?(coder: NSCoder) { nil }

    override func sections() -> [LedgerUIListSection] {
        let settings = LedgerAgentSettings.shared
        return [
            LedgerUIListSection(
                header: String(localized: "后台"),
                footer: String(localized: "回答期间在后台播放无声音频，锁屏后 Pilot 也能做完，不影响你正在听的音乐。关掉后只用系统给的后台时间，较长的回答可能被中断，回到 App 时会自动接着做。"),
                rows: [Self.toggle(String(localized: "后台保持运行"), on: settings.keepsAwake, identifier: "ledger-agent-keep-awake") {
                    settings.setKeepsAwake($0)
                }]),
            LedgerUIListSection(header: String(localized: "发给模型的内容"), footer: nil, rows: [
                Self.text(String(localized: "你的问题、本次对话，以及 Pilot 调用工具后得到的结果（例如汇总金额、匹配到的流水）。不会发送整本账本文件，也不会发送 Git 凭据或本机路径。")),
            ]),
        ]
    }
}

// MARK: - 内置 Linux

struct LedgerLinuxSettingsPage: View {
    @State private var route: LedgerAgentSettingsRoute?

    var body: some View {
        let open: (LedgerAgentSettingsRoute) -> Void = { route = $0 }
        LedgerUIKitPage { LedgerLinuxSettingsController(open: open) }
            .ledgerUIKitPageChrome(String(localized: "内置 Linux"))
            .navigationDestination(item: $route) { LedgerAgentSettingsDestination(route: $0) }
    }
}

/// 内置 Linux — the switch for the assistant's bash tool, what the unpacked
/// system takes on disk, and a reset for a system a command broke.
@MainActor
private final class LedgerLinuxSettingsController: LedgerUIListController {
    private let installer = LedgerLinuxInstaller.shared
    private let open: (LedgerAgentSettingsRoute) -> Void
    private var usage: Int64?
    private var note: String?
    private var installed: Bool?

    init(open: @escaping (LedgerAgentSettingsRoute) -> Void) {
        self.open = open
        super.init(appearance: .plain)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        watch(installer.objectWillChange)
    }

    override func reload() {
        if installer.isInstalled != installed {
            installed = installer.isInstalled
            refreshUsage()
        }
        super.reload()
    }

    private func refreshUsage() {
        Task {
            usage = await Task.detached { LedgerLinuxMachine.shared.diskUsage() }.value
            reload()
        }
    }

    override func sections() -> [LedgerUIListSection] {
        let open = self.open
        var sections: [LedgerUIListSection] = []
        if !installer.isInstalled {
            sections.append(LedgerUIListSection(header: nil, footer: nil, rows: [LedgerUIListRow(configure: { cell in
                cell.contentConfiguration = UIHostingConfiguration { LedgerLinuxInstallCard() }.margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }, action: nil)]))
        }
        func link(_ title: String, _ symbol: String, _ route: LedgerAgentSettingsRoute, _ identifier: String?) -> LedgerUIListRow {
            LedgerUIListRow(configure: { cell in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.textProperties.font = LedgerUI.font(LedgerType.body)
                content.textProperties.color = .ledgerThemed(.ink)
                content.image = UIImage(systemName: symbol)
                content.imageProperties.tintColor = .ledgerThemed(.ink)
                cell.contentConfiguration = content
                cell.accessories = [.disclosureIndicator()]
                cell.accessibilityIdentifier = identifier
                cell.accessibilityTraits = .button
            }, action: { open(route) })
        }
        sections.append(LedgerUIListSection(header: String(localized: "使用"), footer: nil, rows: [
            link(String(localized: "终端"), "terminal", .terminal, "ledger-linux-terminal"),
            link(String(localized: "文件（/root）"), "folder", .files("/root"), "ledger-linux-files"),
            link(String(localized: "整个系统（/）"), "externaldrive", .files("/"), nil),
        ]))
        sections.append(LedgerUIListSection(
            header: nil,
            footer: String(localized: "Pilot 可以在 App 内置的 Alpine Linux 里运行命令和 Python 脚本，只能看到本次对话的草稿（挂在 /workspace）。改动和平时一样经过校验才写入账本。命令在手机上模拟运行，比电脑慢得多。"),
            rows: [Self.toggle(String(localized: "让 Pilot 使用内置 Linux"), on: LedgerLinuxMachine.isEnabled,
                               identifier: "ledger-agent-linux-toggle") { LedgerLinuxMachine.setEnabled($0) }]))
        let usage = self.usage
        let space = LedgerUIListRow(configure: { cell in
            var content = UIListContentConfiguration.valueCell()
            content.text = String(localized: "占用空间")
            content.textProperties.font = LedgerUI.font(LedgerType.body)
            content.textProperties.color = .ledgerThemed(.ink)
            content.secondaryText = usage.map { $0 == 0 ? String(localized: "未安装") : ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            content.secondaryTextProperties.font = LedgerUI.font(LedgerType.body)
            content.secondaryTextProperties.color = .ledgerThemed(.meta)
            cell.contentConfiguration = content
            if usage == nil {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessories = [.customView(configuration: .init(customView: spinner, placement: .trailing()))]
            }
        }, action: nil)
        let reset = LedgerUIListRow(configure: { cell in
            var content = UIListContentConfiguration.cell()
            content.text = String(localized: "重置系统")
            content.textProperties.font = LedgerUI.font(LedgerType.body)
            content.textProperties.color = .systemRed
            cell.contentConfiguration = content
            cell.accessibilityIdentifier = "ledger-agent-linux-reset"
            cell.accessibilityTraits = .button
        }, action: { [weak self] in
            guard let self else { return }
            let deferred = LedgerLinuxMachine.shared.reset()
            installer.refresh()
            note = deferred ? String(localized: "重新打开 App 后重置。") : String(localized: "已重置，需要时重新下载。")
            refreshUsage()
        })
        sections.append(LedgerUIListSection(
            header: nil, footer: note ?? String(localized: "重置会删除用 apk 装过的软件包和系统里的文件，账本不受影响。"),
            rows: [space, reset]))
        return sections
    }
}

// MARK: - The model list

struct LedgerAgentModelPickerPage: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let dismiss = self.dismiss
        LedgerUIKitPage(make: { LedgerAgentModelPickerController { dismiss() } },
                        update: { $0.query = query })
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .searchable(text: $query, prompt: Text("搜索或输入模型 ID"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(settings.providerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .tint(BalancedPalette.fill)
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
}

/// The selected provider's models: its own list once fetched with the saved
/// key, else the built-in catalog. Searchable because OpenRouter lists
/// hundreds; a typed id is accepted as is. The star keeps a model for the
/// chat page's switcher.
@MainActor
private final class LedgerAgentModelPickerController: LedgerUIListController {
    private let settings = LedgerAgentSettings.shared
    private let done: () -> Void
    var query = "" {
        didSet { if query != oldValue { reload() } }
    }

    private struct Model {
        let id: String
        let title: String
        let levels: [LedgerAgentThinking]
    }

    init(done: @escaping () -> Void) {
        self.done = done
        super.init(appearance: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        watch(settings.objectWillChange)
    }

    private var all: [Model] {
        if let listed = settings.listedModels { return listed.map { .init(id: $0.id, title: $0.title, levels: $0.thinking) } }
        return (settings.catalog.provider(settings.choice.provider)?.models ?? []).map { .init(id: $0.id, title: $0.title, levels: $0.thinking) }
    }

    private func choose(_ id: String) {
        settings.select(model: id)
        done()
    }

    override func sections() -> [LedgerUIListSection] {
        let settings = self.settings
        var sections: [LedgerUIListSection] = []
        if let error = settings.listError {
            sections.append(LedgerUIListSection(header: nil, footer: nil, rows: [LedgerUIListRow(configure: { cell in
                cell.contentConfiguration = UIHostingConfiguration {
                    StatusBanner(message: error) { settings.clearListError() }
                }.margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }, action: nil)]))
        }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let models = needle.isEmpty ? all : all.filter { $0.id.lowercased().contains(needle) || $0.title.lowercased().contains(needle) }
        var rows: [LedgerUIListRow] = []
        let typed = query.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty, !models.contains(where: { $0.id == typed }) {
            rows.append(Self.text(String(localized: "使用「\(typed)」"), titleColor: .tintColor) { [weak self] in self?.choose(typed) })
        }
        for model in models {
            rows.append(LedgerUIListRow(configure: { cell in
                var content = UIListContentConfiguration.subtitleCell()
                content.text = model.title
                content.textProperties.font = LedgerUI.font(LedgerType.body)
                content.textProperties.color = .ledgerThemed(.ink)
                content.secondaryText = model.id
                content.secondaryTextProperties.font = LedgerUI.mono(LedgerType.note)
                content.secondaryTextProperties.color = .ledgerThemed(.meta)
                content.textToSecondaryTextVerticalPadding = 2
                cell.contentConfiguration = content
                let starred = settings.isFavorite(model: model.id)
                let star = UIButton(type: .system)
                star.setImage(UIImage(systemName: starred ? "star.fill" : "star",
                                      withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)), for: .normal)
                star.tintColor = starred ? .ledgerThemed(.ink) : .ledgerThemed(.meta)
                star.accessibilityLabel = starred ? String(localized: "取消收藏") : String(localized: "收藏")
                star.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
                star.addAction(UIAction { _ in
                    settings.toggleFavorite(model: model.id, title: model.title, levels: model.levels)
                }, for: .touchUpInside)
                var accessories: [UICellAccessory] = []
                if model.id == settings.choice.model {
                    accessories.append(.checkmark(options: .init(tintColor: .ledgerThemed(.ink))))
                }
                accessories.append(.customView(configuration: .init(customView: star, placement: .trailing(),
                                                                   reservedLayoutWidth: .custom(36))))
                cell.accessories = accessories
                cell.accessibilityTraits = model.id == settings.choice.model ? [.button, .selected] : .button
            }, action: { [weak self] in self?.choose(model.id) }))
        }
        var header: String?
        if settings.listing {
            header = String(localized: "正在向 \(settings.providerTitle) 拉取…")
        } else if let listed = settings.listedModels {
            header = String(localized: "\(settings.providerTitle) 提供的 \(listed.count) 个模型")
        } else if !settings.choice.isCustom {
            header = String(localized: "内置目录")
        }
        var footer: String?
        if settings.listedModels == nil, !settings.choice.isCustom {
            footer = String(localized: "内置目录随 App 更新。点右上角刷新，用已保存的 Key 拉取服务商当前提供的模型。")
        } else if settings.listedModels != nil {
            footer = String(localized: "目录里没有的模型，思考强度最高给到「高」，不支持时由服务端忽略。")
        }
        sections.append(LedgerUIListSection(header: header, footer: footer, rows: rows))
        return sections
    }
}
#endif
