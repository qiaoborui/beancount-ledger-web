#if os(iOS)
import UIKit

/// The ⌘K command palette's state: the query, its rows
/// (`LedgerCommandPaletteCatalog`) and the highlighted one.
@MainActor
final class LedgerCommandPaletteModel {
    var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    private(set) var results: [LedgerCommandPaletteItem]
    var selectedIndex = 0 {
        didSet { if selectedIndex != oldValue { onMove() } }
    }

    let commands: [LedgerCommandPaletteItem]
    let accounts: [LedgerCommandPaletteItem]
    var run: (LedgerCommandAction) -> Void = { _ in }
    var close: () -> Void = {}
    /// The rows are others, or another one is highlighted.
    var onResults: () -> Void = {}
    var onMove: () -> Void = {}

    init(commands: [LedgerCommandPaletteItem], accounts: [LedgerCommandPaletteItem]) {
        self.commands = commands
        self.accounts = accounts
        results = commands
    }

    private func refresh() {
        results = LedgerCommandPaletteCatalog.results(query: query, commands: commands, accounts: accounts)
        onResults()
        selectedIndex = 0
    }

    /// ↑ / ↓, wrapping round.
    func move(_ offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + results.count) % results.count
    }

    /// Return: runs the highlighted row.
    func activate() {
        guard results.indices.contains(selectedIndex) else { return }
        run(results[selectedIndex].action)
    }
}

/// Opens the palette over whatever is in front, or closes it again.
@MainActor
enum LedgerCommandPalettePresenter {
    private static weak var current: LedgerCommandPaletteController?

    static func toggle(context: LedgerCommandContext, accounts: [LedgerAccount],
                       perform: @escaping @MainActor @Sendable (LedgerCommandAction) -> Void) {
        if let current, current.presentingViewController != nil {
            current.dismiss(animated: true)
            return
        }
        guard let top = LedgerTopController.find(), !top.isBeingPresented else { return }
        let model = LedgerCommandPaletteModel(commands: LedgerCommandPaletteCatalog.commands(context: context),
                                              accounts: LedgerCommandPaletteCatalog.accountItems(accounts))
        let controller = LedgerCommandPaletteController(model: model)
        model.close = { [weak controller] in controller?.dismiss(animated: true) }
        model.run = { [weak controller] action in
            guard let controller else { return }
            // The palette goes first, so a page or a sheet the action opens
            // is not presented under it.
            controller.dismiss(animated: true) { perform(action) }
        }
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .crossDissolve
        top.present(controller, animated: true)
        current = controller
    }
}

/// The palette: a search field over a list of pages, actions and accounts, in
/// a panel near the top of the window, as Spotlight sits; a click outside
/// closes it. Its key commands take ↑ ↓ (and ⌃P ⌃N) and Esc ahead of the
/// search field, except while an input method is composing, where those keys
/// pick and cancel candidates. Return is the field's own, so it confirms a
/// composition before it runs a row.
@MainActor
final class LedgerCommandPaletteController: UIViewController {
    let model: LedgerCommandPaletteModel
    private let panel = UIView()
    /// The hairline around the panel, half of it outside.
    private let edge = UIView()
    private let field = UITextField()
    private let table = UITableView(frame: .zero, style: .plain)
    private lazy var tall = table.heightAnchor.constraint(equalToConstant: 0)
    /// A row and the room under it.
    private static let step: CGFloat = 46

    init(model: LedgerCommandPaletteModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let veil = UIView()
        veil.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        veil.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closePalette)))
        LedgerUIPins(veil, in: view).set(.zero)

        panel.backgroundColor = .ledgerThemed(.page)
        panel.layer.cornerRadius = LedgerRound.inset
        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.18
        panel.layer.shadowRadius = 30
        panel.layer.shadowOffset = CGSize(width: 0, height: 12)
        panel.accessibilityViewIsModal = true
        panel.accessibilityIdentifier = "command-palette"

        let glass = LedgerUI.symbol("magnifyingglass", size: 17, weight: .medium, color: .ledgerThemed(.meta))
        glass.setContentHuggingPriority(.required, for: .horizontal)
        field.placeholder = String(localized: "前往页面、执行操作或查找账户")
        field.text = model.query
        field.textColor = .ledgerThemed(.ink)
        field.tintColor = .systemBlue
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .go
        field.delegate = self
        field.accessibilityIdentifier = "command-palette-field"
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            model.query = field.text ?? ""
        }, for: .editingChanged)
        let search = LedgerUI.stack([glass, field], axis: .horizontal, spacing: 10, alignment: .center)
        search.isLayoutMarginsRelativeArrangement = true
        search.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.rule)

        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = Self.step
        table.sectionHeaderTopPadding = 0
        // The room over and under the rows, which goes with them.
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 8))
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 8))
        table.contentInsetAdjustmentBehavior = .never
        table.dataSource = self
        table.delegate = self
        table.register(PaletteCell.self, forCellReuseIdentifier: "row")

        let content = LedgerUI.stack([search, rule, table])
        LedgerUIPins(content, in: panel).set(.zero)
        edge.isUserInteractionEnabled = false
        edge.layer.cornerRadius = LedgerRound.inset + 0.5
        edge.layer.cornerCurve = .continuous
        edge.layer.borderWidth = 1
        LedgerUIPins(edge, in: panel).set(NSDirectionalEdgeInsets(top: -0.5, leading: -0.5, bottom: -0.5, trailing: -0.5))
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        let wide = panel.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        // Where it does not fit over the keyboard, half of what is too much
        // goes over the top.
        let room = UILayoutGuide(), whole = UILayoutGuide()
        view.addLayoutGuide(room)
        view.addLayoutGuide(whole)
        let high = whole.topAnchor.constraint(equalTo: room.topAnchor)
        high.priority = .defaultHigh
        NSLayoutConstraint.activate([
            wide, tall, high,
            room.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            room.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            whole.topAnchor.constraint(equalTo: panel.topAnchor, constant: -72),
            whole.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            whole.centerYAnchor.constraint(lessThanOrEqualTo: room.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            panel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            search.heightAnchor.constraint(equalToConstant: 52),
            rule.heightAnchor.constraint(equalToConstant: 1),
        ])
        dress()
        fit()
        model.onResults = { [weak self] in self?.reload() }
        model.onMove = { [weak self] in self?.mark() }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (controller: LedgerCommandPaletteController, _) in
            controller.dress()
            controller.table.reloadData()
        }
        // Account names stay off the app switcher's snapshot and out from
        // under the privacy cover.
        NotificationCenter.default.addObserver(self, selector: #selector(resign),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        DispatchQueue.main.async { [weak self] in self?.field.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panel.layer.shadowPath = UIBezierPath(roundedRect: panel.bounds, cornerRadius: LedgerRound.inset).cgPath
    }

    private func dress() {
        field.font = LedgerUI.font(LedgerType.body)
        edge.layer.borderColor = UIColor.ledgerThemed(.rule).resolvedColor(with: traitCollection).cgColor
    }

    /// As tall as its rows, up to about nine of them.
    private func fit() {
        tall.constant = min(420, CGFloat(model.results.count) * Self.step + 16)
    }

    private func reload() {
        fit()
        table.reloadData()
        table.contentOffset.y = 0
    }

    /// Draws the highlight where it went, with its row in sight.
    private func mark() {
        for cell in table.visibleCells {
            guard let cell = cell as? PaletteCell, let index = table.indexPath(for: cell), model.results.indices.contains(index.row) else { continue }
            cell.fill(model.results[index.row], selected: index.row == model.selectedIndex)
        }
        guard model.results.indices.contains(model.selectedIndex), table.numberOfRows(inSection: 0) == model.results.count else { return }
        table.scrollToRow(at: IndexPath(row: model.selectedIndex, section: 0), at: .none, animated: false)
    }

    @objc private func resign() {
        guard presentingViewController != nil, !isBeingDismissed else { return }
        dismiss(animated: false)
    }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveUp)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveDown)),
            UIKeyCommand(input: "p", modifierFlags: .control, action: #selector(moveUp)),
            UIKeyCommand(input: "n", modifierFlags: .control, action: #selector(moveDown)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closePalette)),
        ]
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(moveUp) || action == #selector(moveDown) || action == #selector(closePalette) {
            // An input method has marked text in the search field.
            return field.markedTextRange == nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func accessibilityPerformEscape() -> Bool {
        model.close()
        return true
    }

    @objc private func moveUp() { model.move(-1) }
    @objc private func moveDown() { model.move(1) }
    @objc private func closePalette() { model.close() }
}

extension LedgerCommandPaletteController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        model.activate()
        return false
    }
}

extension LedgerCommandPaletteController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { model.results.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        if let cell = cell as? PaletteCell, model.results.indices.contains(indexPath.row) {
            cell.fill(model.results[indexPath.row], selected: indexPath.row == model.selectedIndex)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        model.selectedIndex = indexPath.row
        model.activate()
    }
}

/// A row: its symbol, its name over what it belongs to, and its shortcut.
@MainActor
private final class PaletteCell: UITableViewCell {
    private let ground = UIView()
    private let icon = UIImageView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let shortcut = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        ground.layer.cornerRadius = LedgerRound.small
        ground.layer.cornerCurve = .continuous
        ground.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: LedgerRound.small))
        LedgerUIPins(ground, in: contentView, bottom: 2).set(NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        icon.contentMode = .center
        subtitle.lineBreakMode = .byTruncatingMiddle
        let words = LedgerUI.stack([title, subtitle], spacing: 1)
        words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        for label in [title, subtitle] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        shortcut.setContentHuggingPriority(.required, for: .horizontal)
        shortcut.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = LedgerUI.stack([icon, words, shortcut], axis: .horizontal, spacing: 12, alignment: .center)
        row.translatesAutoresizingMaskIntoConstraints = false
        ground.addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 24),
            row.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
        ])
        ground.isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        ground.alpha = highlighted ? 0.75 : 1
    }

    func fill(_ item: LedgerCommandPaletteItem, selected: Bool) {
        icon.image = LedgerAgentRowType.symbol(item.symbol, size: 15, weight: .medium)
        icon.tintColor = .ledgerThemed(selected ? .ink : .meta)
        title.text = item.title
        title.font = LedgerUI.font(LedgerType.body, selected ? .medium : .regular)
        title.textColor = .ledgerThemed(.ink)
        subtitle.isHidden = item.subtitle == nil
        subtitle.text = item.subtitle
        subtitle.font = LedgerAgentRowType.font(LedgerType.note, .regular, relativeTo: .caption1)
        subtitle.textColor = .ledgerThemed(.meta)
        shortcut.isHidden = item.shortcut == nil
        shortcut.text = item.shortcut
        shortcut.font = .monospacedDigitSystemFont(ofSize: LedgerType.note, weight: .regular)
        shortcut.textColor = .ledgerThemed(.meta)
        ground.backgroundColor = selected ? .ledgerThemed(.sunken) : .clear
        ground.accessibilityLabel = LedgerUI.spoken([item.title, item.subtitle ?? "", item.shortcut ?? ""])
        ground.accessibilityTraits = selected ? [.button, .selected] : .button
        ground.accessibilityIdentifier = "command-palette-\(item.id)"
    }
}
#endif
