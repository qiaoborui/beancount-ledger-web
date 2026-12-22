#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// The ledger's memory folder, as the user reads and edits it: MEMORY.md,
/// which every conversation carries, and the topic files the assistant
/// reads when they matter. The assistant keeps them up to date on its own;
/// this page is where the user corrects, reorganises or clears them.
///
/// The page is UIKit (`LedgerAgentMemoryController`) under SwiftUI's bar and
/// stack: it is pushed from Pilot 设置 and from the history drawer, which draws
/// the app's own bar over it (`ledgerSubpageChrome`).
struct LedgerAgentMemoryView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var file: String?
    @State private var creating: LedgerAgentMemoryNewFile?
    /// Counts the changes made on the pages over this one.
    @State private var changes = 0

    var body: some View {
        let open: (String) -> Void = { file = $0 }
        let create: (Set<String>) -> Void = { creating = LedgerAgentMemoryNewFile(existing: $0) }
        let dismiss = self.dismiss
        let shownChanges = self.changes
        LedgerUIKitPage(make: { LedgerAgentMemoryController(session: session, open: open, create: create) { dismiss() } },
                        update: { $0.changes = shownChanges })
            .terminalNativeChrome()
            .ledgerSubpageChrome(String(localized: "记忆"))
            .privacySensitive()
            .navigationDestination(item: $file) { path in
                LedgerAgentMemoryFileView(path: path) { changes += 1 }
            }
            .sheet(item: $creating) { creating in
                NavigationStack {
                    LedgerAgentMemoryNewFileView(existing: creating.existing) { changes += 1 }
                }
                .environmentObject(session)
            }
    }
}

struct LedgerAgentMemoryNewFile: Identifiable {
    let id = UUID()
    let existing: Set<String>
}

/// The memory page: 使用记忆, the overview, the topic files, the cloud copy,
/// and a field that asks the assistant for a change.
@MainActor
private final class LedgerAgentMemoryController: LedgerUIColumnController, UITextViewDelegate {
    private let session: LedgerSession
    private let settings = LedgerAgentSettings.shared
    private let memorySync = LedgerAgentMemorySync.shared
    private let sessions = LedgerAgentSessions.shared
    private let open: (String) -> Void
    private let create: (Set<String>) -> Void
    private let leave: () -> Void
    private var files: [String: String] = [:]
    private var updated: [String: Date] = [:]
    private var loaded = false
    private var query = ""
    var changes = 0 {
        didSet { if changes != oldValue { reload() } }
    }

    private let banner = LedgerUIStatusBanner()
    // 使用记忆
    private let switchTile = LedgerUIRowTile("brain", onWell: true)
    private let switchDetail = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    private let switchNote = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    private var usesMemory: UISwitch!
    // 总览
    private let index = LedgerUIPressable()
    private let indexDate = UILabel()
    private let indexPreview = UILabel()
    private let indexGauge = LedgerUIGauge()
    private let indexBytes = UILabel()
    // 记忆文件
    private let topicsLabel = LedgerUISectionLabel(String(localized: "记忆文件"))
    private let search = LedgerUISearchField(placeholder: String(localized: "搜索记忆文件"), identifier: "ledger-agent-memory-query")
    private let topicsEmpty = LedgerUI.label(String(localized: "Pilot 先看每个文件开头的说明，和问题有关才读全文。还没有的话，和 Pilot 聊聊「我的信用卡几号还款」，它会自己建。"),
                                             font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 3)
    private let noMatch = LedgerUI.label(String(localized: "没有找到相关的记忆文件"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    private let topics = UIStackView()
    private var topicsShape: [String]?
    private let topicsNote = LedgerUI.label(String(localized: "Pilot 先看每个文件开头的说明，和问题有关才读全文，所以记忆多了也不会每次都占上下文。"),
                                            font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)
    // 云端
    private let cloud = UIView()
    private let cloudStatus = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    private let cloudError = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.expense))
    private var syncButton: UIButton!
    private let syncSpinner = UIActivityIndicatorView(style: .medium)
    private var clear: UIButton!
    // The request bar.
    private let bar = UIView()
    private let request = UITextView()
    private let requestPlaceholder = UILabel()
    private let send = UIButton(type: .custom)
    private var requestHeight: NSLayoutConstraint!

    init(session: LedgerSession, open: @escaping (String) -> Void, create: @escaping (Set<String>) -> Void,
         leave: @escaping () -> Void) {
        self.session = session
        self.open = open
        self.create = create
        self.leave = leave
        super.init(top: 8)
    }

    required init?(coder: NSCoder) { nil }

    private var topicNames: [String] {
        files.keys.filter { $0 != LedgerAgentMemoryLayout.indexName }.sorted()
    }

    private var shownTopics: [String] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return topicNames }
        return topicNames.filter {
            $0.localizedCaseInsensitiveContains(words)
                || LedgerAgentMemoryLayout.description(of: files[$0] ?? "").localizedCaseInsensitiveContains(words)
        }
    }

    override var footAnchor: NSLayoutYAxisAnchor { view.bottomAnchor }

    override func build() {
        banner.onClose = { [weak self] in self?.banner.show(nil) }
        banner.show(nil)
        add(banner)
        column.setCustomSpacing(12, after: banner)
        add(switchCard())
        add(indexSection())
        add(topicsSection())
        add(cloudSection())
        clear = UIButton(type: .system)
        clear.setAttributedTitle(NSAttributedString(string: String(localized: "清空记忆"), attributes: [
            .font: LedgerUI.font(LedgerType.body, .medium), .foregroundColor: UIColor.ledgerThemed(.expense),
        ]), for: .normal)
        clear.accessibilityIdentifier = "ledger-agent-memory-clear"
        clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        clear.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            confirm(String(localized: "清空记忆？"),
                    message: String(localized: "Pilot 会忘掉记下的所有偏好和习惯，之后再从对话里重新学。同步后其他设备和云端也会清空。"),
                    action: String(localized: "清空"), from: clear) { [weak self] in self?.clearAll() }
        }, for: .touchUpInside)
        add(LedgerUI.padded(clear, UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)))
        buildBar()

        watch(settings.objectWillChange)
        watch(memorySync.objectWillChange)
        memorySync.$revision.dropFirst().sink { [weak self] _ in self?.reload() }.store(in: &cancellables)
        reload()
        Task { await memorySync.syncNow() }
    }

    private var cancellables: Set<AnyCancellable> = []

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The column's end clears the request bar, which floats over it.
        let covered = max(0, view.bounds.maxY - bar.frame.minY - view.safeAreaInsets.bottom)
        if scroll.contentInset.bottom != covered {
            scroll.contentInset.bottom = covered
            scroll.verticalScrollIndicatorInsets.bottom = covered
        }
    }

    // MARK: Sections

    /// 使用记忆, with how much the assistant holds.
    private func switchCard() -> UIView {
        let settings = self.settings
        usesMemory = LedgerUI.toggle(settings.usesMemory, identifier: "ledger-agent-uses-memory", label: String(localized: "使用记忆")) {
            settings.setUsesMemory($0)
        }
        let title = LedgerUI.label(String(localized: "使用记忆"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        let text = LedgerUI.stack([title, switchDetail], spacing: 2)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let head = LedgerUI.stack([switchTile, text, usesMemory], axis: .horizontal, spacing: 12, alignment: .center)
        let card = LedgerUIWell(radius: 16)
        let stack = LedgerUI.stack([head, switchNote], spacing: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        pin(stack, in: card, 14)
        return card
    }

    /// MEMORY.md: what every conversation carries, with its first lines and
    /// how much of its room is used.
    private func indexSection() -> UIView {
        let label = LedgerUISectionLabel(String(localized: "总览"), aside: String(localized: "每次对话都会带上"))
        let name = LedgerUI.label(LedgerAgentMemoryLayout.indexName, font: LedgerUI.mono(LedgerType.note, .medium), color: .ledgerThemed(.ink), lines: 1)
        indexDate.numberOfLines = 1
        let head = LedgerUI.stack([name, LedgerUI.spacer(), indexDate, LedgerUI.chevron()], axis: .horizontal, spacing: 8, alignment: .center)
        indexPreview.numberOfLines = 4
        indexBytes.numberOfLines = 1
        let gauge = LedgerUI.stack([indexGauge, indexBytes], spacing: 5)
        let stack = LedgerUI.stack([head, indexPreview, gauge], spacing: 10)
        index.backgroundColor = .ledgerThemed(.sunken)
        index.radius = 16
        index.pressedFill = .ledgerThemed(.sunken)
        index.hold(stack, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        index.accessibilityIdentifier = "ledger-agent-memory-index"
        index.onTap = { [weak self] in self?.open(LedgerAgentMemoryLayout.indexName) }
        let note = LedgerUI.label(String(localized: "只放每次都用得上的规则；超过约 3 KB 时 Pilot 会把成块的细节挪进下面的记忆文件。"),
                                  font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)
        let section = UIStackView(arrangedSubviews: [label, index, LedgerUI.padded(note, UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 2))])
        section.axis = .vertical
        section.setCustomSpacing(6, after: label)
        section.setCustomSpacing(8, after: index)
        return LedgerUI.padded(section, UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    }

    private func topicsSection() -> UIView {
        var plus = UIButton.Configuration.plain()
        plus.image = LedgerAgentRowType.symbol("plus", size: 15, weight: .medium)
        plus.baseForegroundColor = .ledgerThemed(.ink)
        plus.contentInsets = .zero
        let new = UIButton(configuration: plus)
        new.accessibilityLabel = String(localized: "新建记忆文件")
        new.accessibilityIdentifier = "ledger-agent-memory-new"
        new.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            create(Set(files.keys))
        }, for: .touchUpInside)
        let head = UIView()
        topicsLabel.translatesAutoresizingMaskIntoConstraints = false
        new.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(topicsLabel)
        head.addSubview(new)
        NSLayoutConstraint.activate([
            topicsLabel.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            topicsLabel.topAnchor.constraint(equalTo: head.topAnchor),
            topicsLabel.bottomAnchor.constraint(equalTo: head.bottomAnchor),
            new.leadingAnchor.constraint(equalTo: topicsLabel.trailingAnchor),
            new.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: 12),
            new.bottomAnchor.constraint(equalTo: head.bottomAnchor),
            new.widthAnchor.constraint(equalToConstant: 44),
            new.heightAnchor.constraint(equalToConstant: 28),
        ])
        search.onChange = { [weak self] in
            self?.query = $0
            self?.apply()
        }
        topics.axis = .vertical
        noMatch.textAlignment = .center
        let section = UIStackView(arrangedSubviews: [
            head, LedgerUI.padded(search, UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)),
            LedgerUI.padded(topicsEmpty, UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)),
            LedgerUI.padded(noMatch, UIEdgeInsets(top: 28, left: 0, bottom: 28, right: 0)),
            topics, LedgerUI.padded(topicsNote, UIEdgeInsets(top: 8, left: 2, bottom: 0, right: 2)),
        ])
        section.axis = .vertical
        return LedgerUI.padded(section, UIEdgeInsets(top: 12, left: 0, bottom: 0, right: 0))
    }

    private func cloudSection() -> UIView {
        let label = LedgerUISectionLabel(String(localized: "云端"))
        let title = LedgerUI.label(String(localized: "上次同步"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        let text = LedgerUI.stack([title, cloudStatus], spacing: 2)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let memorySync = self.memorySync
        syncButton = LedgerUI.capsule(String(localized: "立即同步"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink),
                                      fill: .ledgerThemed(.page), height: 36, horizontal: 14) {
            Task { await memorySync.syncNow() }
        }
        syncButton.configuration?.background.strokeColor = .ledgerThemed(.edge)
        syncButton.configuration?.background.strokeWidth = 0.5
        syncButton.accessibilityIdentifier = "ledger-agent-memory-sync"
        syncButton.setContentHuggingPriority(.required, for: .horizontal)
        syncSpinner.hidesWhenStopped = true
        syncSpinner.translatesAutoresizingMaskIntoConstraints = false
        syncButton.addSubview(syncSpinner)
        NSLayoutConstraint.activate([
            syncSpinner.centerXAnchor.constraint(equalTo: syncButton.centerXAnchor),
            syncSpinner.centerYAnchor.constraint(equalTo: syncButton.centerYAnchor),
        ])
        let head = LedgerUI.stack([LedgerUIRowTile("arrow.triangle.2.circlepath", size: 34, onWell: true), text, syncButton],
                                  axis: .horizontal, spacing: 12, alignment: .center)
        let note = LedgerUI.label(String(localized: "记忆同步到账本仓库的 agent-memory 分支，其它设备读同一份，也会把学到的写回来。两边同时改了同一个文件时按行合并。"),
                                  font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)
        let card = LedgerUIWell(radius: 16)
        let stack = LedgerUI.stack([head, cloudError, note], spacing: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        pin(stack, in: card, 14)
        let section = UIStackView(arrangedSubviews: [label, card])
        section.axis = .vertical
        section.setCustomSpacing(6, after: label)
        let padded = LedgerUI.padded(section, UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        cloud.addSubview(padded)
        padded.translatesAutoresizingMaskIntoConstraints = false
        pin(padded, in: cloud, 0)
        return cloud
    }

    private func pin(_ view: UIView, in box: UIView, _ inset: CGFloat) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -inset),
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -inset),
        ])
    }

    /// One topic file: its path, what it is for, its size and age.
    private func topicRow(_ path: String, rule: Bool) -> UIView {
        let folder = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : nil
        let file = path.split(separator: "/").last.map(String.init) ?? path
        let detail = LedgerAgentMemoryLayout.description(of: files[path] ?? "")
        var meta = [LedgerAgentBytes.text(files[path]?.utf8.count ?? 0)]
        if let date = updated[path] { meta.append(LedgerAgentArtifactAge.text(date)) }
        let name = NSMutableAttributedString()
        if let folder {
            name.append(NSAttributedString(string: folder + "/", attributes: [.font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta)]))
        }
        name.append(NSAttributedString(string: file, attributes: [.font: LedgerUI.mono(LedgerType.note, .medium), .foregroundColor: UIColor.ledgerThemed(.ink)]))
        let nameLabel = UILabel()
        nameLabel.attributedText = name
        nameLabel.lineBreakMode = .byTruncatingTail
        let detailLabel = LedgerUI.label(detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary), lines: 2)
        detailLabel.isHidden = detail.isEmpty
        let metaLabel = LedgerUI.label(meta.joined(separator: " · "), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
        let text = LedgerUI.stack([nameLabel, detailLabel, metaLabel], spacing: 3)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let chevron = LedgerUI.chevron()
        let chevronBox = LedgerUI.padded(chevron, UIEdgeInsets(top: 12, left: 0, bottom: 0, right: 0))
        let row = LedgerUI.stack([LedgerUIRowTile("doc.text"), text, chevronBox], axis: .horizontal, spacing: 12, alignment: .top)
        let press = LedgerUIPressable()
        press.pressedFill = .clear
        press.hold(row, insets: UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0))
        press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        press.accessibilityLabel = [path, detail, meta.joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: "，")
        press.onTap = { [weak self] in self?.open(path) }
        if rule {
            let line = UIView()
            line.backgroundColor = .ledgerThemed(.rule)
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor, constant: 50),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                line.bottomAnchor.constraint(equalTo: press.bottomAnchor),
                line.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }
        return press
    }

    // MARK: Request

    /// 告诉 Pilot 要改什么: the request goes to a new conversation, where the
    /// assistant changes the files with its memory tools.
    private func buildBar() {
        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        material.clipsToBounds = true
        material.layer.cornerCurve = .continuous
        material.layer.borderWidth = 0.5
        material.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(material)
        request.font = .preferredFont(forTextStyle: .body)
        request.textColor = .ledgerThemed(.ink)
        request.backgroundColor = .clear
        request.textContainerInset = UIEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        request.textContainer.lineFragmentPadding = 0
        request.returnKeyType = .send
        request.delegate = self
        request.accessibilityIdentifier = "ledger-agent-memory-request"
        request.accessibilityLabel = String(localized: "告诉 Pilot 要更改或删除什么")
        requestPlaceholder.text = String(localized: "告诉 Pilot 要更改或删除什么")
        requestPlaceholder.font = .preferredFont(forTextStyle: .body)
        requestPlaceholder.textColor = .placeholderText
        requestPlaceholder.isAccessibilityElement = false
        send.setImage(LedgerAgentRowType.symbol("arrow.up", size: 15, weight: .semibold), for: .normal)
        send.tintColor = .white
        send.layer.cornerRadius = 16
        send.accessibilityLabel = String(localized: "发送")
        send.addAction(UIAction { [weak self] _ in self?.sendRequest() }, for: .touchUpInside)
        for view in [request, requestPlaceholder, send] {
            view.translatesAutoresizingMaskIntoConstraints = false
            material.contentView.addSubview(view)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        requestHeight = request.heightAnchor.constraint(equalToConstant: 36)
        let keyboard = view.keyboardLayoutGuide
        keyboard.usesBottomSafeArea = false
        let aboveKeyboard = bar.bottomAnchor.constraint(lessThanOrEqualTo: keyboard.topAnchor, constant: -8)
        let aboveSafeArea = bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        aboveSafeArea.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            aboveKeyboard, aboveSafeArea,
            material.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            material.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            material.topAnchor.constraint(equalTo: bar.topAnchor),
            material.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            request.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: 16),
            request.topAnchor.constraint(equalTo: material.contentView.topAnchor, constant: 8),
            request.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -8),
            requestHeight,
            requestPlaceholder.leadingAnchor.constraint(equalTo: request.leadingAnchor),
            requestPlaceholder.trailingAnchor.constraint(equalTo: request.trailingAnchor),
            requestPlaceholder.topAnchor.constraint(equalTo: request.topAnchor, constant: 5),
            send.leadingAnchor.constraint(equalTo: request.trailingAnchor, constant: 8),
            send.trailingAnchor.constraint(equalTo: material.contentView.trailingAnchor, constant: -8),
            send.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -8),
            send.widthAnchor.constraint(equalToConstant: 32),
            send.heightAnchor.constraint(equalToConstant: 32),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: LedgerAgentMemoryController, _) in
            controller.paintBar()
        }
        paintBar()
        fitRequest()
    }

    private func paintBar() {
        guard let material = bar.subviews.first else { return }
        material.layer.borderColor = UIColor.ledgerThemed(.edge).resolvedColor(with: traitCollection).cgColor
        let empty = requestText.isEmpty
        send.backgroundColor = .ledgerThemed(empty ? .edge : .ink)
        // A disabled SwiftUI button faded with it.
        send.alpha = empty ? 0.6 : 1
        send.isEnabled = !empty
        requestPlaceholder.isHidden = !request.text.isEmpty
    }

    private var requestText: String { request.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One to four lines tall, scrolling beyond.
    private func fitRequest() {
        let width = max(request.bounds.width, 100)
        let line = request.font?.lineHeight ?? 20
        let fitting = request.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let most = ceil(line * 4) + 10
        let height = min(max(fitting, ceil(line) + 10), most)
        request.isScrollEnabled = fitting > most
        if requestHeight.constant != height { requestHeight.constant = height }
        bar.subviews.first?.layer.cornerRadius = min(26, (height + 16) / 2)
    }

    func textViewDidChange(_ textView: UITextView) {
        paintBar()
        fitRequest()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n" else { return true }
        sendRequest()
        return false
    }

    private func sendRequest() {
        let text = requestText
        guard !text.isEmpty else { return }
        request.text = ""
        request.resignFirstResponder()
        textViewDidChange(request)
        if !sessions.current.isRunning, !sessions.busyElsewhere { sessions.startNew() }
        sessions.queuedQuestion = String(localized: "改一下你的记忆：\(text)\n（先看 MEMORY.md 和相关的记忆文件，用 edit_memory / write_memory 改，改完告诉我改了哪些文件。）")
        leave()
    }

    // MARK: Drawing

    override func apply() {
        guard isViewLoaded, usesMemory != nil else { return }
        let total = files.values.reduce(0) { $0 + $1.utf8.count }
        switchTile.setDimmed(!settings.usesMemory)
        if usesMemory.isOn != settings.usesMemory { usesMemory.setOn(settings.usesMemory, animated: true) }
        LedgerUI.set(switchDetail, files.isEmpty ? String(localized: "还没有记下任何东西")
            : String(localized: "\(files.count) 个文件 · 共 \(LedgerAgentBytes.text(total))"),
            font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        LedgerUI.set(switchNote, settings.usesMemory ? String(localized: "Pilot 会在对话里自己记下偏好和习惯，下次直接照做。")
            : String(localized: "关掉后 Pilot 不读也不更新记忆，下面的内容仍然保留。"),
            font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)

        let name = LedgerAgentMemoryLayout.indexName
        let preview = Self.preview(of: files[name] ?? "")
        indexDate.isHidden = updated[name] == nil
        LedgerUI.set(indexDate, updated[name].map { LedgerAgentArtifactAge.text($0) } ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        if preview.isEmpty {
            indexPreview.isHidden = !loaded
            LedgerUI.set(indexPreview, String(localized: "还没有记忆。和 Pilot 说「记住……」，或者点进来直接写。"),
                         font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        } else {
            indexPreview.isHidden = false
            LedgerUI.set(indexPreview, preview, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary), lineSpacing: 3)
        }
        let indexSize = files[name]?.utf8.count ?? 0
        indexGauge.fraction = Double(indexSize) / Double(LedgerAgentMemoryLayout.maxIndexBytes)
        LedgerUI.set(indexBytes, "\(LedgerAgentBytes.text(indexSize)) / \(LedgerAgentBytes.text(LedgerAgentMemoryLayout.maxIndexBytes))",
                     font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        index.accessibilityLabel = name + "，" + (preview.isEmpty ? "" : preview)

        let names = topicNames
        let shown = shownTopics
        topicsLabel.setAside(names.isEmpty ? nil : "\(names.count)")
        search.superview?.isHidden = names.count <= 6
        topicsEmpty.superview?.isHidden = !names.isEmpty
        noMatch.superview?.isHidden = names.isEmpty || !shown.isEmpty
        topics.isHidden = shown.isEmpty
        topicsNote.superview?.isHidden = shown.isEmpty
        let shape = shown.map { path in
            [path, files[path] ?? "", updated[path].map { LedgerAgentArtifactAge.text($0) } ?? ""].joined(separator: "\u{1F}")
        }
        if shape != topicsShape {
            topicsShape = shape
            for view in topics.arrangedSubviews { view.removeFromSuperview() }
            for (offset, path) in shown.enumerated() { topics.addArrangedSubview(topicRow(path, rule: offset < shown.count - 1)) }
        }

        cloud.isHidden = !memorySync.available
        if memorySync.running {
            LedgerUI.set(cloudStatus, String(localized: "正在同步…"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            syncSpinner.startAnimating()
        } else {
            LedgerUI.set(cloudStatus, memorySync.lastSynced.map { $0.formatted(.relative(presentation: .named)) } ?? String(localized: "还没有"),
                         font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            syncSpinner.stopAnimating()
        }
        syncButton.isEnabled = !memorySync.running
        syncButton.titleLabel?.alpha = memorySync.running ? 0 : 1
        cloudError.isHidden = memorySync.error == nil
        LedgerUI.set(cloudError, memorySync.error ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.expense))
        clear.superview?.isHidden = files.isEmpty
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

    private func reload() {
        Task { await load() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if loaded { reload() }
    }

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
        apply()
    }

    private func clearAll() {
        guard let repository = session.localRepository else { return }
        Task {
            await repository.workspace.clearAgentMemory()
            LedgerAgentCloudSync.shared.localChanged()
            await load()
        }
    }
}

// MARK: - One file

/// One memory file, edited as plain Markdown.
struct LedgerAgentMemoryFileView: View {
    let path: String
    let onChange: () -> Void
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor: LedgerAgentMemoryEditor

    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        self.onChange = onChange
        _editor = StateObject(wrappedValue: LedgerAgentMemoryEditor(path: path))
    }

    var body: some View {
        let dismiss = self.dismiss
        let isIndex = path == LedgerAgentMemoryLayout.indexName
        LedgerUIKitPage { LedgerAgentMemoryFileController(editor: editor) }
            .terminalNativeChrome()
            .ledgerSubpageChrome(isIndex ? String(localized: "总览") : path, actions: AnyView(
                Button { editor.save(editor.text) } label: {
                    Text("保存").font(.system(size: LedgerType.body, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(editor.canSave ? BalancedPalette.ink : BalancedPalette.meta)
                .disabled(!editor.canSave)
                .accessibilityIdentifier("ledger-agent-memory-save")
            ))
            .privacySensitive()
            .onAppear {
                editor.start(session: session, onChange: onChange) { dismiss() }
            }
    }
}

/// A memory file's text as it is edited and as it was saved, shared by the
/// page and its bar's 保存.
@MainActor
final class LedgerAgentMemoryEditor: ObservableObject {
    @Published var text = ""
    @Published private(set) var saved = ""
    @Published private(set) var loaded = false
    @Published var error: String?
    /// Set when the text is put back from the file, so the page shows it.
    @Published private(set) var revision = 0
    let path: String
    private weak var session: LedgerSession?
    private var started = false
    private var onChange: () -> Void = {}
    private var leave: () -> Void = {}

    var isIndex: Bool { path == LedgerAgentMemoryLayout.indexName }
    var limit: Int { isIndex ? LedgerAgentMemoryLayout.maxIndexBytes : LedgerAgentMemoryLayout.maxFileBytes }
    var canSave: Bool { loaded && text != saved }

    init(path: String) {
        self.path = path
    }

    func start(session: LedgerSession, onChange: @escaping () -> Void, leave: @escaping () -> Void) {
        guard !started else { return }
        started = true
        self.session = session
        self.onChange = onChange
        self.leave = leave
        Task { await load() }
    }

    private func load() async {
        guard let repository = session?.localRepository else { return }
        text = (await repository.workspace.agentMemoryFiles()[path] ?? "").trimmingCharacters(in: .newlines)
        saved = text
        loaded = true
        revision += 1
    }

    func save(_ content: String, leaving: Bool = false) {
        guard let repository = session?.localRepository else { return }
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
                error = nil
                revision += 1
                onChange()
                if leaving { leave() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
private final class LedgerAgentMemoryFileController: LedgerUIColumnController, UITextViewDelegate {
    private let editor: LedgerAgentMemoryEditor
    private let banner = LedgerUIStatusBanner()
    private let bytes = UILabel()
    private let gauge = LedgerUIGauge()
    private let textView = UITextView()
    private let placeholder = UILabel()
    private let note = LedgerUI.label(font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)
    private var delete: UIButton!
    private var shownRevision = -1

    init(editor: LedgerAgentMemoryEditor) {
        self.editor = editor
        super.init(top: 8)
    }

    required init?(coder: NSCoder) { nil }

    override func build() {
        banner.onClose = { [weak self] in self?.editor.error = nil }
        add(banner)
        column.setCustomSpacing(12, after: banner)
        let path = LedgerUI.label(editor.path, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
        bytes.setContentHuggingPriority(.required, for: .horizontal)
        add(LedgerUI.stack([path, LedgerUI.spacer(), bytes], axis: .horizontal, spacing: 8, alignment: .firstBaseline))
        add(gauge, gap: 8)

        let well = LedgerUIWell(radius: 16)
        textView.font = LedgerUI.mono(LedgerType.note)
        textView.textColor = .ledgerThemed(.ink)
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.delegate = self
        textView.accessibilityIdentifier = "ledger-agent-memory-editor"
        placeholder.numberOfLines = 0
        placeholder.font = LedgerUI.mono(LedgerType.note)
        placeholder.textColor = .ledgerThemed(.edge)
        placeholder.text = editor.isIndex ? String(localized: "## 偏好\n- 说「这个月」指自然月\n- 美团外卖记 Expenses:Food:Delivery") : String(localized: "- 一条一行")
        placeholder.isAccessibilityElement = false
        for view in [textView, placeholder] {
            view.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(view)
        }
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 9),
            textView.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -9),
            textView.topAnchor.constraint(equalTo: well.topAnchor, constant: 6),
            textView.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -6),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 360),
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 5),
            placeholder.trailingAnchor.constraint(equalTo: textView.trailingAnchor, constant: -5),
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 8),
        ])
        add(well, gap: 14)

        let tip = LedgerUIWell(radius: 14)
        let bulb = LedgerUI.symbol("lightbulb", size: 13, color: .ledgerThemed(.meta))
        LedgerUI.set(note, editor.isIndex ? String(localized: "一条一行，写成 Pilot 下次可以直接照做的话。不要写密码、验证码或卡号。")
            : String(localized: "开头 --- 之间的 description 是 Pilot 决定要不要读这个文件的依据。"),
            font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lineSpacing: 2)
        let row = LedgerUI.stack([bulb, note], axis: .horizontal, spacing: 10, alignment: .firstBaseline)
        row.translatesAutoresizingMaskIntoConstraints = false
        tip.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: tip.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: tip.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: tip.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: tip.bottomAnchor, constant: -12),
        ])
        add(tip, gap: 12)

        delete = UIButton(type: .system)
        delete.setAttributedTitle(NSAttributedString(
            string: editor.isIndex ? String(localized: "清空总览") : String(localized: "删除这个文件"),
            attributes: [.font: LedgerUI.font(LedgerType.body, .medium), .foregroundColor: UIColor.ledgerThemed(.expense)]), for: .normal)
        delete.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        delete.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let isIndex = editor.isIndex
            confirm(isIndex ? String(localized: "清空总览？") : String(localized: "删除这个记忆文件？"),
                    action: isIndex ? String(localized: "清空") : String(localized: "删除"), from: delete) { [weak self] in
                self?.editor.save("", leaving: !isIndex)
            }
        }, for: .touchUpInside)
        add(delete, gap: 16)
        watch(editor.objectWillChange)
    }

    func textViewDidChange(_ textView: UITextView) {
        editor.text = textView.text
    }

    override func apply() {
        guard isViewLoaded else { return }
        if editor.revision != shownRevision {
            shownRevision = editor.revision
            if textView.text != editor.text { textView.text = editor.text }
            if editor.revision > 0, editor.text == editor.saved { textView.resignFirstResponder() }
        }
        placeholder.isHidden = !(editor.text.isEmpty && editor.loaded)
        let count = editor.text.utf8.count
        LedgerUI.set(bytes, "\(LedgerAgentBytes.text(count)) / \(LedgerAgentBytes.text(editor.limit))", font: LedgerUI.font(LedgerType.note),
                     color: count > editor.limit ? .ledgerThemed(.expense) : .ledgerThemed(.meta))
        gauge.fraction = Double(count) / Double(editor.limit)
        banner.show(editor.error)
        delete.isHidden = editor.saved.isEmpty
    }
}

// MARK: - A new topic file

/// Starts a topic file: a path and the one line that says when to read it.
struct LedgerAgentMemoryNewFileView: View {
    let existing: Set<String>
    let onCreate: () -> Void
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var form = LedgerAgentMemoryNewFileForm()

    var body: some View {
        LedgerUIKitPage { LedgerAgentMemoryNewFileController(form: form) }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("新建主题文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { create() }
                        .disabled(form.path.trimmingCharacters(in: .whitespaces).isEmpty
                            || form.description.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
    }

    private func create() {
        guard let clean = LedgerAgentMemoryLayout.clean(form.path), clean != LedgerAgentMemoryLayout.indexName else {
            form.error = String(localized: "文件名只能用小写英文、数字和 -，最多两层目录。")
            return
        }
        guard !existing.contains(clean) else {
            form.error = String(localized: "已经有 \(clean) 了。")
            return
        }
        guard let repository = session.localRepository else { return }
        Task {
            do {
                try await repository.workspace.saveAgentMemoryFile(clean, text: LedgerAgentMemoryLayout.withDescription("", form.description))
                LedgerAgentCloudSync.shared.localChanged()
                onCreate()
                dismiss()
            } catch {
                form.error = error.localizedDescription
            }
        }
    }
}

@MainActor
final class LedgerAgentMemoryNewFileForm: ObservableObject {
    @Published var path = ""
    @Published var description = ""
    @Published var error: String?
}

@MainActor
private final class LedgerAgentMemoryNewFileController: LedgerUIListController {
    private let form: LedgerAgentMemoryNewFileForm
    private let path = UITextField()
    private let when = UITextField()
    private let banner = LedgerUIStatusBanner()

    init(form: LedgerAgentMemoryNewFileForm) {
        self.form = form
        super.init(appearance: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        path.attributedPlaceholder = NSAttributedString(string: String(localized: "merchants 或 accounts/credit-cards"),
                                                        attributes: [.font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.placeholderText])
        path.font = LedgerUI.mono(LedgerType.note)
        path.autocapitalizationType = .none
        path.autocorrectionType = .no
        path.spellCheckingType = .no
        path.addAction(UIAction { [weak self] _ in self?.form.path = self?.path.text ?? "" }, for: .editingChanged)
        when.placeholder = String(localized: "例如：信用卡账单日、还款日和还款账户")
        when.font = .preferredFont(forTextStyle: .body)
        when.addAction(UIAction { [weak self] _ in self?.form.description = self?.when.text ?? "" }, for: .editingChanged)
        banner.onClose = { [weak self] in self?.form.error = nil }
        super.viewDidLoad()
        watch(form.$error.removeDuplicates().dropFirst())
    }

    private static func holding(_ view: UIView, in cell: UICollectionViewListCell, inset: UIEdgeInsets) {
        cell.contentConfiguration = nil
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor, constant: inset.left),
            view.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor, constant: -inset.right),
            view.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: inset.top),
            view.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -inset.bottom),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
    }

    override func sections() -> [LedgerUIListSection] {
        var sections: [LedgerUIListSection] = []
        if let error = form.error {
            let banner = self.banner
            banner.show(error)
            sections.append(LedgerUIListSection(header: nil, footer: nil, rows: [LedgerUIListRow(configure: { cell in
                Self.holding(banner, in: cell, inset: UIEdgeInsets(top: 0, left: -20, bottom: 0, right: -20))
                cell.backgroundConfiguration = .clear()
            }, action: nil)]))
        }
        let path = self.path, when = self.when
        sections.append(LedgerUIListSection(header: String(localized: "文件名"), footer: String(localized: "小写英文、数字和 -，最多两层目录，.md 可以不写。"),
                                            rows: [LedgerUIListRow(configure: { Self.holding(path, in: $0, inset: UIEdgeInsets(top: 12, left: 0, bottom: 11, right: 0)) }, action: nil)]))
        sections.append(LedgerUIListSection(header: String(localized: "什么时候该读它"), footer: nil,
                                            rows: [LedgerUIListRow(configure: { Self.holding(when, in: $0, inset: UIEdgeInsets(top: 12, left: 0, bottom: 11, right: 0)) }, action: nil)]))
        return sections
    }
}

// MARK: - Pieces

/// A 3pt bar for how much of a limit is used; it turns
/// `expense` near the end.
@MainActor
final class LedgerUIGauge: UIView {
    private let fill = UIView()
    var fraction: Double = 0 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .ledgerThemed(.rule)
        layer.cornerRadius = 1.5
        fill.layer.cornerRadius = 1.5
        addSubview(fill)
        isAccessibilityElement = false
        heightAnchor.constraint(equalToConstant: 3).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let value = min(max(fraction, 0), 1)
        fill.backgroundColor = value > 0.9 ? .ledgerThemed(.expense) : .ledgerThemed(.ink)
        fill.frame = CGRect(x: 0, y: 0, width: max(value > 0 ? 3 : 0, bounds.width * value), height: bounds.height)
    }
}

/// `LedgerAgentSearchField`: the page's own capsule for searching.
@MainActor
final class LedgerUISearchField: UIView {
    private let field = UITextField()
    private let clear = UIButton(type: .system)
    var onChange: ((String) -> Void)?

    init(placeholder: String, identifier: String) {
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerRadius = 20
        let glass = LedgerUI.symbol("magnifyingglass", size: 14, color: .ledgerThemed(.meta))
        field.placeholder = placeholder
        field.font = LedgerUI.font(LedgerType.body)
        field.returnKeyType = .search
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.accessibilityIdentifier = identifier
        field.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
        clear.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clear.tintColor = .ledgerThemed(.meta)
        clear.accessibilityLabel = String(localized: "清除")
        clear.isHidden = true
        clear.addAction(UIAction { [weak self] _ in
            self?.field.text = ""
            self?.changed()
        }, for: .touchUpInside)
        let row = LedgerUI.stack([glass, field, clear], axis: .horizontal, spacing: 8, alignment: .center)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 40),
            clear.widthAnchor.constraint(equalToConstant: 32),
            clear.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func changed() {
        clear.isHidden = (field.text ?? "").isEmpty
        onChange?(field.text ?? "")
    }
}
#endif
