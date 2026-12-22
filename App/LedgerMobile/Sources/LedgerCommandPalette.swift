#if os(iOS)
import SwiftUI
import UIKit

/// The ⌘K command palette's state: the query, its rows
/// (`LedgerCommandPaletteCatalog`) and the highlighted one.
@MainActor
final class LedgerCommandPaletteModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    @Published private(set) var results: [LedgerCommandPaletteItem]
    @Published var selectedIndex = 0

    let commands: [LedgerCommandPaletteItem]
    let accounts: [LedgerCommandPaletteItem]
    var run: (LedgerCommandAction) -> Void = { _ in }
    var close: () -> Void = {}

    init(commands: [LedgerCommandPaletteItem], accounts: [LedgerCommandPaletteItem]) {
        self.commands = commands
        self.accounts = accounts
        results = commands
    }

    private func refresh() {
        results = LedgerCommandPaletteCatalog.results(query: query, commands: commands, accounts: accounts)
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

/// The palette's controller. Its key commands take ↑ ↓ (and ⌃P ⌃N) and Esc
/// ahead of the search field, except while an input method is composing,
/// where those keys pick and cancel candidates. Return is the field's own
/// submit, so it confirms a composition before it runs a row.
@MainActor
final class LedgerCommandPaletteController: UIHostingController<LedgerCommandPaletteView> {
    let model: LedgerCommandPaletteModel

    init(model: LedgerCommandPaletteModel) {
        self.model = model
        super.init(rootView: LedgerCommandPaletteView(model: model))
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // Account names stay off the app switcher's snapshot and out from
        // under the privacy cover.
        NotificationCenter.default.addObserver(self, selector: #selector(resign),
                                               name: UIApplication.willResignActiveNotification, object: nil)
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
            return !composing
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func moveUp() { model.move(-1) }
    @objc private func moveDown() { model.move(1) }
    @objc private func closePalette() { model.close() }

    /// An input method has marked text in the search field.
    private var composing: Bool {
        guard isViewLoaded else { return false }
        return Self.firstResponder(in: view)?.markedTextRange != nil
    }

    private static func firstResponder(in view: UIView) -> (any UITextInput)? {
        if view.isFirstResponder, let input = view as? any UITextInput { return input }
        for subview in view.subviews {
            if let input = firstResponder(in: subview) { return input }
        }
        return nil
    }
}

/// A search field over a list of pages, actions and accounts, in a panel
/// near the top of the window, as Spotlight sits; a click outside closes it.
struct LedgerCommandPaletteView: View {
    @ObservedObject var model: LedgerCommandPaletteModel
    @FocusState private var focused: Bool
    private static let rowHeight: CGFloat = 44

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.close() }
                .accessibilityHidden(true)
            panel
                .frame(maxWidth: 600)
                .padding(.horizontal, 20)
                .padding(.top, 72)
        }
        .onAppear {
            DispatchQueue.main.async { focused = true }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(BalancedPalette.meta)
                TextField(String(localized: "前往页面、执行操作或查找账户"), text: $model.query)
                    .balancedFont(size: LedgerType.body)
                    .foregroundStyle(BalancedPalette.ink)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onSubmit { model.activate() }
                    .accessibilityIdentifier("command-palette-field")
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            Rectangle().fill(BalancedPalette.rule).frame(height: 1)
            list
        }
        .background(BalancedPalette.page, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous).stroke(BalancedPalette.rule, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("command-palette")
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
                        row(item, selected: index == model.selectedIndex) {
                            model.selectedIndex = index
                            model.activate()
                        }
                        .id(item.id)
                    }
                }
                .padding(8)
            }
            // As tall as its rows, up to about nine of them.
            .frame(height: min(420, CGFloat(model.results.count) * (Self.rowHeight + 2) + 16))
            .onChange(of: model.selectedIndex) { _, index in
                guard model.results.indices.contains(index) else { return }
                proxy.scrollTo(model.results[index].id)
            }
        }
    }

    private func row(_ item: LedgerCommandPaletteItem, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .balancedFont(size: LedgerType.note, relativeTo: .caption)
                            .foregroundStyle(BalancedPalette.meta)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if let shortcut = item.shortcut {
                    Text(shortcut)
                        .font(.system(size: LedgerType.note, weight: .regular).monospacedDigit())
                        .foregroundStyle(BalancedPalette.meta)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(selected ? BalancedPalette.sunken : Color.clear,
                        in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("command-palette-\(item.id)")
    }
}
#endif
