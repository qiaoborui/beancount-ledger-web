#if os(iOS)
import SwiftUI
import UIKit

// What the first run's page draws: 豆豆's greeting, the ways in, and the
// ledger a conversation has put together so far (账本结构).

// MARK: - The welcome

/// 豆豆 over the greeting, where the launch cover's mark lands on a first run
/// (`LedgerLaunchHandoff`), which stands in for it meanwhile.
struct LedgerUISetupMascot: LedgerUIFormContent {
    var size: CGFloat

    func makeContentView() -> any UIView & UIContentView { MascotView(self) }

    private struct Mark: View {
        let size: CGFloat
        var body: some View {
            LedgerMascotView(size: size).opacity(LedgerLaunchHandoff.flight.landing ? 0 : 1)
        }
    }

    private final class MascotView: LedgerUIFormContentView<LedgerUISetupMascot> {
        private var mark: UIView!

        override func build() {
            let size = content.size
            mark = UIHostingConfiguration { LedgerAgentHostedScene(content: Mark(size: size)) }.margins(.all, 0).makeContentView()
            mark.backgroundColor = .clear
            mark.isUserInteractionEnabled = false
            mark.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(mark)
            NSLayoutConstraint.activate([
                mark.widthAnchor.constraint(equalToConstant: size),
                mark.heightAnchor.constraint(equalToConstant: size),
                mark.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                mark.topAnchor.constraint(equalTo: box.topAnchor),
                mark.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            pin(box, .zero)
            accessibilityElementsHidden = true
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The page around it is still being laid out.
            DispatchQueue.main.async { [weak self] in self?.tell() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { LedgerLaunchHandoff.greetingMark = nil }
        }

        private func tell() {
            guard window != nil, mark.bounds.width > 0 else { return }
            LedgerLaunchHandoff.greetingMark = mark.convert(mark.bounds, to: nil)
        }
    }
}

/// A way in: a symbol in a round, a title over its detail, and a chevron, on a
/// card that is dark for the one most people take.
struct LedgerUISetupWay: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    var symbol: String
    var prominent = false
    var enabled = true
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { WayView(self) }

    private final class WayView: LedgerUIFormContentView<LedgerUISetupWay> {
        private let press = ImportPress()

        override func build() {
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }

        override func fill() {
            for old in press.subviews { old.removeFromSuperview() }
            let dark = content.prominent
            let ink = UIColor.ledgerThemed(dark ? .onFill : .ink), page = UIColor.ledgerThemed(.page)
            let title = LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.body, .medium), color: ink)
            let detail = LedgerUI.label(content.detail, font: LedgerUI.font(LedgerType.note), color: dark ? page.faded(0.7) : .ledgerThemed(.meta))
            let symbol = LedgerUI.symbol(content.symbol, size: 16, weight: .medium, color: ink)
            symbol.contentMode = .center
            let round = LedgerUIWell(color: dark ? page.faded(0.14) : page, radius: 20)
            symbol.translatesAutoresizingMaskIntoConstraints = false
            round.addSubview(symbol)
            let chevron = LedgerUI.symbol("chevron.right", size: 12, weight: .semibold,
                                          color: dark ? UIColor.ledgerThemed(.onFill).faded(0.6) : .ledgerThemed(.edge))
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
            let words = LedgerUI.stack([title, detail], spacing: 2)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = LedgerUI.stack([round, words, chevron], axis: .horizontal, spacing: 14, alignment: .center)
            // Held back, the words fade into the card, which fades itself.
            let card = UIColor.ledgerThemed(dark ? .fill : .sunken)
            row.alpha = content.enabled ? 1 : 0.5
            let ground = LedgerUIWell(color: content.enabled ? card : card.faded(0.5), radius: LedgerRound.card)
            LedgerUIPins(row, in: ground, top: 16, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            NSLayoutConstraint.activate([
                round.widthAnchor.constraint(equalToConstant: 40),
                round.heightAnchor.constraint(equalToConstant: 40),
                symbol.centerXAnchor.constraint(equalTo: round.centerXAnchor),
                symbol.centerYAnchor.constraint(equalTo: round.centerYAnchor),
            ])
            press.hold(ground)
            press.words = [title, detail]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
            press.allow(content.enabled)
            press.alpha = 1
        }
    }
}

private extension UIColor {
    /// The theme's color, seen through in the light and the dark alike.
    func faded(_ alpha: CGFloat) -> UIColor {
        UIColor { traits in self.resolvedColor(with: traits).withAlphaComponent(alpha) }
    }
}

// MARK: - 账本结构

/// What the page says while there is nothing on it.
struct LedgerUISetupEmpty: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { EmptyPlanView(self) }

    private final class EmptyPlanView: LedgerUIFormContentView<LedgerUISetupEmpty> {
        private let words = UILabel()

        override func build() {
            words.numberOfLines = 0
            let card = LedgerAgentCardSurface()
            LedgerUIPins(words, in: card, top: 16, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            pin(card, .zero)
        }

        override func fill() {
            LedgerUI.set(words, content.text, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary), lineSpacing: 3)
        }
    }
}

/// The ledger as 创建 would write it, in the user's words, and the files that
/// makes, each a tap away from its text.
struct LedgerUISetupPlan: LedgerUIFormContent {
    struct Account: Equatable {
        var name: String
        /// What is in it to begin with, if anything.
        var balance: String?
        var owed = false
    }

    struct Group: Equatable {
        var title: String
        var accounts: [Account]
    }

    struct Chips: Equatable {
        var title: String
        var names: [String]
    }

    struct Setting: Equatable {
        var label: String
        var value: String
    }

    struct File: Equatable {
        var path: String
        var text: String
    }

    var title: String
    var state: String
    var ready: Bool
    var base: String
    var groups: [Group]
    var categories: [Chips]
    var settings: [Setting]
    var files: [File]

    func makeContentView() -> any UIView & UIContentView { PlanView(self) }

    private final class PlanView: LedgerUIFormContentView<LedgerUISetupPlan> {
        private let column = UIStackView()
        /// The files whose text is open.
        private var open: Set<String> = []

        override func build() {
            column.axis = .vertical
            column.spacing = 12
            let card = LedgerAgentCardSurface()
            LedgerUIPins(column, in: card, top: 14, bottom: 14).set(NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            pin(card, .zero)
            accessibilityIdentifier = "ai-onboarding-plan"
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            let title = LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            let state = note(content.state, token: content.ready ? .income : .meta)
            column.addArrangedSubview(LedgerUI.stack([title, LedgerUI.spacer(), state], axis: .horizontal, spacing: 8, alignment: .firstBaseline))
            column.addArrangedSubview(LedgerUI.label(content.base, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta)))
            for group in content.groups { column.addArrangedSubview(titled(group.title, SetupWell(group.accounts.map(account)), spacing: 4)) }
            for chips in content.categories {
                column.addArrangedSubview(titled(chips.title, LedgerUIBudgetFlow(chips.names.map(chip), spacing: 6, gap: 6), spacing: 6))
            }
            column.addArrangedSubview(SetupWell(content.settings.map(setting), inset: 14))
            let files = titled(String(localized: "会写入的文件"), SetupWell(content.files.map(file), inset: 14), spacing: 6)
            files.accessibilityIdentifier = "ai-onboarding-plan-files"
            column.addArrangedSubview(files)
        }

        private func note(_ text: String, token: LedgerThemeToken = .meta) -> UILabel {
            LedgerUI.label(text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(token))
        }

        private func titled(_ title: String, _ view: UIView, spacing: CGFloat) -> UIView {
            LedgerUI.stack([LedgerUI.padded(note(title), UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)), view], spacing: spacing)
        }

        private func account(_ account: Account) -> UIView {
            let name = LedgerUI.label(account.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            let balance = account.balance.map {
                LedgerUI.label($0, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(account.owed ? .expense : .ink))
            }
            name.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            balance?.setContentHuggingPriority(.required, for: .horizontal)
            balance?.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let row = LedgerUI.stack([name, balance].compactMap { $0 }, axis: .horizontal, spacing: 12, alignment: .firstBaseline)
            row.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
                row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
                row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                box.heightAnchor.constraint(greaterThanOrEqualToConstant: 42),
            ])
            return box
        }

        private func chip(_ name: String) -> UIView {
            let label = LedgerUI.label(name, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.ink), lines: 1)
            let chip = SetupWell([], radius: nil)
            label.translatesAutoresizingMaskIntoConstraints = false
            chip.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 11),
                label.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -11),
                label.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
                label.topAnchor.constraint(greaterThanOrEqualTo: chip.topAnchor),
                chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            ])
            return chip
        }

        private func setting(_ setting: Setting) -> UIView {
            let label = note(setting.label)
            label.widthAnchor.constraint(equalToConstant: 40).isActive = true
            let value = LedgerUI.label(setting.value, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink), lines: 2)
            return LedgerUI.padded(LedgerUI.stack([label, value], axis: .horizontal, spacing: 10, alignment: .firstBaseline),
                                   UIEdgeInsets(top: 11, left: 14, bottom: 11, right: 14))
        }

        private func file(_ file: File) -> UIView {
            let row = SetupFile(file, open: open.contains(file.path))
            row.turned = { [weak self] isOpen in
                if isOpen { self?.open.insert(file.path) } else { self?.open.remove(file.path) }
            }
            return row
        }
    }
}

/// `ledgerInsetWell`: rows on the page's color with a hairline around them, and
/// one between them; a capsule without `radius`.
@MainActor
private final class SetupWell: UIView {
    private let radius: CGFloat?

    init(_ rows: [UIView], inset: CGFloat = 0, radius: CGFloat? = LedgerRound.inset) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.page)
        layer.cornerRadius = radius ?? 0
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SetupWell, _) in view.paint() }
        guard !rows.isEmpty else { return }
        clipsToBounds = true
        let column = LedgerUI.stack(rows)
        LedgerUIPins(column, in: self).set(.zero)
        for row in rows.dropLast() {
            let line = UIView()
            line.backgroundColor = .ledgerThemed(.rule)
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                line.trailingAnchor.constraint(equalTo: trailingAnchor),
                line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                line.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() { layer.borderColor = UIColor.ledgerThemed(.rule).resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        if radius == nil { layer.cornerRadius = min(bounds.width, bounds.height) / 2 }
    }
}

/// A file's path, which opens on its text.
@MainActor
private final class SetupFile: UIView {
    var turned: ((Bool) -> Void)?
    private let press = LedgerUIEntryControl()
    private let chevron = LedgerUI.symbol("chevron.right", size: SetupFile.arrow, weight: .bold, color: .label)
    private let file: LedgerUISetupPlan.File
    private let column = UIStackView()
    private var text: UIView?
    private var isOpen: Bool
    /// The arrow of a system disclosure, which grows with the body text.
    private static var arrow: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 14.5) }

    init(_ file: LedgerUISetupPlan.File, open: Bool) {
        self.file = file
        isOpen = open
        super.init(frame: .zero)
        clipsToBounds = true
        let path = LedgerUI.label(file.path, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.ink))
        path.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        press.hold(LedgerUI.stack([path, chevron], axis: .horizontal, spacing: 8, alignment: .center),
                   NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        press.heightAnchor.constraint(greaterThanOrEqualToConstant: 24 + SetupFile.arrow).isActive = true
        press.accessibilityLabel = file.path
        press.tap = { [weak self] in self?.turn() }
        column.axis = .vertical
        column.addArrangedSubview(press)
        LedgerUIPins(column, in: self).set(.zero)
        show()
    }

    required init?(coder: NSCoder) { nil }

    private func turn() {
        isOpen.toggle()
        turned?(isOpen)
        if isOpen {
            show()
            text?.isHidden = true
            window?.layoutIfNeeded()
        }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.show()
            self.window?.layoutIfNeeded()
        }
    }

    private func show() {
        if isOpen, text == nil {
            let made = makeText()
            column.addArrangedSubview(made)
            text = made
        }
        if text?.isHidden == isOpen { text?.isHidden = !isOpen }
        text?.alpha = isOpen ? 1 : 0
        chevron.transform = isOpen ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        press.accessibilityValue = isOpen ? String(localized: "已展开") : String(localized: "已收起")
    }

    /// As wide as its longest line, which scrolls.
    private func makeText() -> UIView {
        let words = LedgerAgentRowText()
        let shown = NSAttributedString(string: file.text, attributes: [
            .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.secondary),
        ])
        words.isSelectable = true
        words.attributedText = shown
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        let ground = LedgerUIWell(radius: LedgerRound.small)
        ground.clipsToBounds = true
        for view in [words, scroll] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(words)
        ground.addSubview(scroll)
        NSLayoutConstraint.activate([
            words.widthAnchor.constraint(equalToConstant: ceil(shown.size().width) + 1),
            words.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 10),
            words.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
            words.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            words.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            words.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -20),
            scroll.leadingAnchor.constraint(equalTo: ground.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: ground.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: ground.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: ground.bottomAnchor),
        ])
        let box = UIView()
        LedgerUIPins(ground, in: box, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        return box
    }
}
#endif
