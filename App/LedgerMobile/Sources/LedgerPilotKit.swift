#if os(iOS)
import SwiftUI
import UIKit

// What Pilot's smaller pages are made of: the page that sells it, its skills,
// what is agreed to before the first question, and the download of its Linux.

@MainActor
private enum PilotPiece {
    static func words(_ text: String, _ size: CGFloat = LedgerType.note, _ token: LedgerThemeToken = .meta, weight: UIFont.Weight = .regular,
                      lines: Int = 0, lineSpacing: CGFloat = 0) -> UILabel {
        LedgerUI.label(text, font: LedgerUI.font(size, weight), color: .ledgerThemed(token), lines: lines, lineSpacing: lineSpacing)
    }

    /// Words that keep their width in a line.
    static func firm(_ label: UILabel) -> UILabel {
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    /// Words that take the room others leave in a line.
    static func soft<Kind: UIView>(_ view: Kind) -> Kind {
        view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        return view
    }

    /// `view` on a rounded ground.
    static func ground(_ view: UIView, _ insets: NSDirectionalEdgeInsets, color: UIColor = LedgerUIPalette.surface, radius: CGFloat? = LedgerRound.card) -> UIView {
        let well = LedgerUIWell(color: color, radius: radius)
        LedgerUIPins(view, in: well, top: insets.top, bottom: insets.bottom).set(insets)
        return well
    }

    static func even(_ all: CGFloat) -> NSDirectionalEdgeInsets { NSDirectionalEdgeInsets(top: all, leading: all, bottom: all, trailing: all) }

    /// `LedgerStatusPill`, whose words tests find by themselves.
    static func pill(_ text: String, on: Bool) -> (view: UIView, words: UILabel) {
        let label = firm(words(text, LedgerType.note, on ? .income : .secondary, lines: 1))
        let color = on ? UIColor.ledgerThemed(.income).withAlphaComponent(0.14) : LedgerUIPalette.well
        let well = ground(label, NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10), color: color, radius: nil)
        well.setContentHuggingPriority(.required, for: .horizontal)
        well.setContentCompressionResistancePriority(.required, for: .horizontal)
        return (well, label)
    }

    /// `LedgerAgentTag`.
    static func tag(_ text: String) -> UIView {
        let label = firm(words(text, LedgerType.tiny, .secondary, weight: .medium, lines: 1))
        let well = ground(label, NSDirectionalEdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 7), color: .ledgerThemed(.sunken), radius: nil)
        well.setContentHuggingPriority(.required, for: .horizontal)
        well.setContentCompressionResistancePriority(.required, for: .horizontal)
        return well
    }

    /// Views from the start of a line; the room left at its end takes no gap before it.
    static func start(_ views: [UIView], spacing: CGFloat, alignment: UIStackView.Alignment) -> UIStackView {
        let line = LedgerUI.stack(views + [LedgerUI.spacer()], axis: .horizontal, spacing: spacing, alignment: alignment)
        if let last = views.last { line.setCustomSpacing(0, after: last) }
        return line
    }

    /// At its own width, at the start of the line it is alone on.
    static func leading(_ view: UIView) -> UIView {
        LedgerUI.stack([view, LedgerUI.spacer()], axis: .horizontal, spacing: 0, alignment: .center)
    }

    /// The system's wheel in the app's tint, which grows with the text at the accessibility sizes.
    static func wheel(_ token: LedgerThemeToken = .fill) -> UIView {
        let large = LedgerTextSizeOverride.isLarge
        let wheel = UIActivityIndicatorView(style: large ? .large : .medium)
        wheel.color = .ledgerThemed(token)
        wheel.startAnimating()
        guard large else { return wheel }
        let side = 20 * LedgerTextSizeOverride.growth
        wheel.transform = CGAffineTransform(scaleX: side / 37, y: side / 37)
        wheel.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        holder.addSubview(wheel)
        let height = holder.heightAnchor.constraint(equalToConstant: side)
        height.priority = .defaultHigh
        let width = holder.widthAnchor.constraint(equalToConstant: side)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height, width,
            holder.widthAnchor.constraint(greaterThanOrEqualToConstant: side),
            wheel.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            wheel.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        return holder
    }

    /// A capsule as wide as its card.
    static func capsule(_ id: String, _ title: String, busy: Bool = false, enabled: Bool = true, color: UIColor = LedgerUIPalette.well,
                        token: LedgerThemeToken = .ink, height: CGFloat = 44, tap: @escaping () -> Void) -> ImportPress {
        let press = ImportPress()
        let ground = LedgerUIWell(color: color, radius: nil)
        ground.isUserInteractionEnabled = false
        LedgerUIPins(ground, in: press).set(.zero)
        let label = words(title, LedgerType.body, token, weight: .medium)
        label.textAlignment = .center
        let line = LedgerUI.stack(busy ? [wheel(token == .ink ? .fill : token), label] : [label], axis: .horizontal, spacing: 8, alignment: .center)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        press.addSubview(line)
        NSLayoutConstraint.activate([
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
            line.centerXAnchor.constraint(equalTo: press.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: press.leadingAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
        ])
        press.words = [label]
        press.accessibilityLabel = title
        press.accessibilityIdentifier = id
        press.allow(enabled)
        press.tap = tap
        return press
    }

    /// Words that open a page of the web.
    static func link(_ title: String, _ url: URL, token: LedgerThemeToken, identifier: String? = nil) -> ImportPress {
        let press = ImportPress()
        let label = firm(words(title, LedgerType.note, token, lines: 1))
        press.hold(label, centered: true)
        press.words = [label]
        press.accessibilityLabel = title
        press.accessibilityIdentifier = identifier
        press.accessibilityTraits = .link
        press.tap = { UIApplication.shared.open(url) }
        press.setContentHuggingPriority(.required, for: .horizontal)
        // No taller than its words where nothing else says so.
        let least = press.heightAnchor.constraint(equalTo: label.heightAnchor)
        least.priority = .defaultLow
        least.isActive = true
        return press
    }
}

// MARK: - What Pilot costs

/// Whether Pilot is unlocked, and what that means.
struct LedgerUIPilotStatus: LedgerUIFormContent {
    var paid: Bool
    var title: String
    var detail: String
    var pill: String
    /// Only the title stands beside the symbol.
    var large: Bool

    func makeContentView() -> any UIView & UIContentView { StatusView(self) }

    private final class StatusView: LedgerUIFormContentView<LedgerUIPilotStatus> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let well = LedgerUIIconWell(content.paid ? "checkmark.seal.fill" : "sparkles", size: 44, inverted: true)
            let title = PilotPiece.words(content.title, LedgerType.body, .ink, weight: .semibold)
            let detail = PilotPiece.words(content.detail)
            let pill = PilotPiece.pill(content.pill, on: content.paid)
            let text = PilotPiece.soft(LedgerUI.stack(content.large ? [title] : [title, detail], spacing: 2))
            let head = LedgerUI.stack(content.large ? [well, text] : [well, text, pill.view], axis: .horizontal, spacing: 12, alignment: .center)
            let column = LedgerUI.stack(content.large ? [head, detail, PilotPiece.leading(pill.view)] : [head], spacing: 12)
            pin(ImportWords(PilotPiece.ground(column, PilotPiece.even(16)), words: [title, detail, pill.words], identifier: "assistant-status"), .zero)
        }
    }
}

/// What each way to have Pilot includes.
struct LedgerUIPilotPlans: LedgerUIFormContent {
    struct Plan: Equatable {
        var title: String
        var tag: String
        var current: Bool
        var lines: [String]
    }

    var plans: [Plan]

    func makeContentView() -> any UIView & UIContentView { PlansView(self) }

    private final class PlansView: LedgerUIFormContentView<LedgerUIPilotPlans> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let column = LedgerUI.stack(content.plans.map(plan), spacing: 16)
            pin(PilotPiece.ground(column, NSDirectionalEdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18)), .zero)
        }

        private func plan(_ plan: Plan) -> UIView {
            let title = PilotPiece.words(plan.title, LedgerType.body, .ink, weight: .semibold)
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            var head: [UIView] = [title, PilotPiece.words(plan.tag), LedgerUI.spacer()]
            if plan.current { head.append(PilotPiece.pill(String(localized: "当前"), on: true).view) }
            return LedgerUI.stack([LedgerUI.stack(head, axis: .horizontal, spacing: 8, alignment: .firstBaseline)] + plan.lines.map(line), spacing: 8)
        }

        private func line(_ text: String) -> UIView {
            let mark = LedgerUI.symbol("checkmark", size: 11, weight: .semibold, color: .ledgerThemed(.income))
            return LedgerUI.stack([mark, PilotPiece.soft(PilotPiece.words(text, LedgerType.note, .secondary))], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
        }
    }
}

/// What can be bought, 恢复购买 and 管理订阅.
struct LedgerUIPilotShop: LedgerUIFormContent {
    enum Goods: Equatable {
        case asking
        case none(String)
        case some([Product])
    }

    struct Product: Equatable {
        var id: String
        var title: String
        var detail: String
        var symbol: String
        var price: String
        var owned: Bool
        var buying: Bool
    }

    var goods: Goods
    /// A purchase or a restore is under way.
    var busy: Bool
    var restoring: Bool
    var large: Bool
    var buy: LedgerUIFormAction<String>
    var retry: LedgerUIFormAction<Void>
    var restore: LedgerUIFormAction<Void>
    var manage: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ShopView(self) }

    private final class ShopView: LedgerUIFormContentView<LedgerUIPilotShop> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let goods = self.goods()
            let restore = PilotPiece.capsule("assistant-restore", content.restoring ? String(localized: "正在恢复…") : String(localized: "恢复购买"),
                                             busy: content.restoring, enabled: !content.busy) { [weak self] in self?.content.restore.run(()) }
            let manage = PilotPiece.capsule("assistant-manage", String(localized: "管理订阅")) { [weak self] in self?.content.manage.run(()) }
            let column = LedgerUI.stack(goods + [restore, manage])
            if let last = goods.last { column.setCustomSpacing(8, after: last) }
            column.setCustomSpacing(8, after: restore)
            pin(PilotPiece.ground(column, PilotPiece.even(12)), .zero)
        }

        private func goods() -> [UIView] {
            switch content.goods {
            case .asking:
                let wheel = PilotPiece.wheel()
                wheel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                return [wheel]
            case let .none(reason):
                let words = PilotPiece.words(reason)
                words.accessibilityIdentifier = "assistant-products-error"
                let retry = PilotPiece.capsule("assistant-retry", String(localized: "重试")) { [weak self] in self?.content.retry.run(()) }
                return [LedgerUI.padded(LedgerUI.stack([words, retry], spacing: 10), UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))]
            case let .some(products):
                return products.map { product in
                    let row = ProductRow(product, large: content.large)
                    row.isEnabled = !content.busy && !product.owned
                    row.onTap = { [weak self] in self?.content.buy.run(product.id) }
                    return row
                }
            }
        }
    }

    private final class ProductRow: LedgerUIPressable {
        private var wheel: UIView?

        override var automationElements: [Any]? {
            get { words + [wheel].compactMap { $0 } }
            set { super.automationElements = newValue }
        }

        init(_ product: Product, large: Bool) {
            super.init(frame: .zero)
            radius = LedgerRound.inset
            let title = PilotPiece.words(product.title, LedgerType.body, .ink, weight: .medium)
            let detail = PilotPiece.words(product.detail)
            let text = PilotPiece.soft(LedgerUI.stack([title, detail], spacing: 2))
            let end = self.end(product)
            words = [title, detail] + [end.words].compactMap { $0 }
            let content = large
                ? LedgerUI.stack([text, PilotPiece.leading(end.view)], spacing: 8)
                : LedgerUI.stack([LedgerUIIconWell(product.symbol), text, end.view], axis: .horizontal, spacing: 12, alignment: .center)
            hold(content, insets: UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            accessibilityIdentifier = "assistant-buy-\(product.id)"
            accessibilityLabel = LedgerUI.spoken([product.title, product.detail, end.words?.text ?? ""])
        }

        required init?(coder: NSCoder) { nil }

        private func end(_ product: Product) -> (view: UIView, words: UILabel?) {
            if product.owned {
                let pill = PilotPiece.pill(String(localized: "已买断"), on: true)
                return (pill.view, pill.words)
            }
            if product.buying {
                let wheel = PilotPiece.wheel()
                wheel.isAccessibilityElement = true
                wheel.accessibilityIdentifier = "assistant-purchasing-\(product.id)"
                NSLayoutConstraint.activate([
                    wheel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                    wheel.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                ])
                self.wheel = wheel
                return (wheel, nil)
            }
            let price = PilotPiece.firm(PilotPiece.words(product.price, LedgerType.note, .onFill, weight: .semibold, lines: 1))
            let well = LedgerUIWell(color: .ledgerThemed(.fill), radius: nil)
            price.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(price)
            NSLayoutConstraint.activate([
                price.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 12),
                price.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -12),
                price.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                price.topAnchor.constraint(greaterThanOrEqualTo: well.topAnchor),
                well.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            ])
            return (well, price)
        }
    }
}

/// How much of the built-in model is left, and what this device is called there.
struct LedgerUIPilotAllowance: LedgerUIFormContent {
    struct Left: Equatable {
        var title: String
        var share: Double
        var resets: String

        var low: Bool { share < 0.1 }
    }

    var left: Left?
    var device: String

    func makeContentView() -> any UIView & UIContentView { AllowanceView(self) }

    private final class AllowanceView: LedgerUIFormContentView<LedgerUIPilotAllowance> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let first = content.left.map(gauge) ?? waiting()
            let device = self.device()
            let about = LedgerUI.padded(
                PilotPiece.words(String(localized: "内置模型由 DeepSeek 提供，不用填 API Key。对话经 App 的服务转发给 DeepSeek，服务只记录用量，不保存对话内容。")),
                UIEdgeInsets(top: 0, left: 6, bottom: 2, right: 6))
            pin(PilotPiece.ground(LedgerUI.stack([first, device, about], spacing: 10), PilotPiece.even(14)), .zero)
        }

        private func gauge(_ left: Left) -> UIView {
            let title = PilotPiece.words(left.title, LedgerType.body, .ink, weight: .medium)
            let share = PilotPiece.firm(PilotPiece.words(String(localized: "剩余 \(Int((left.share * 100).rounded()))%"), LedgerType.body,
                                                         left.low ? .expense : .ink, weight: .semibold))
            let resets = PilotPiece.words(left.resets)
            let track = LedgerUIWell(color: LedgerUIPalette.well, radius: nil)
            let mark = LedgerUIWell(color: .ledgerThemed(left.low ? .expense : .ink), radius: nil)
            mark.translatesAutoresizingMaskIntoConstraints = false
            track.addSubview(mark)
            let wide = mark.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.0001, min(1, left.share)))
            wide.priority = .init(998)
            NSLayoutConstraint.activate([
                track.heightAnchor.constraint(equalToConstant: 8),
                mark.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                mark.topAnchor.constraint(equalTo: track.topAnchor),
                mark.bottomAnchor.constraint(equalTo: track.bottomAnchor),
                mark.widthAnchor.constraint(greaterThanOrEqualToConstant: 8),
                wide,
            ])
            let head = LedgerUI.stack([PilotPiece.soft(title), share], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
            let column = LedgerUI.padded(LedgerUI.stack([head, track, resets], spacing: 10), UIEdgeInsets(top: 2, left: 4, bottom: 0, right: 4))
            return ImportWords(column, words: [title, share, resets], identifier: "assistant-allowance")
        }

        private func waiting() -> UIView {
            let line = LedgerUI.stack([PilotPiece.words(String(localized: "额度"), LedgerType.body, .ink, weight: .medium), LedgerUI.spacer(),
                                       PilotPiece.firm(PilotPiece.words(String(localized: "读取中…")))],
                                      axis: .horizontal, spacing: 8, alignment: .center)
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            return LedgerUI.padded(line, UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
        }

        private func device() -> UIView {
            let title = PilotPiece.firm(PilotPiece.words(String(localized: "安装标识")))
            let name = PilotPiece.soft(LedgerAgentRowText())
            name.textContainer.maximumNumberOfLines = 1
            name.textContainer.lineBreakMode = .byTruncatingMiddle
            let end = NSMutableParagraphStyle()
            end.alignment = .right
            end.lineBreakMode = .byTruncatingMiddle
            name.attributedText = NSAttributedString(string: content.device, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.secondary), .paragraphStyle: end,
            ])
            let line = LedgerUI.stack([title, name], axis: .horizontal, spacing: 24, alignment: .center)
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            let well = PilotPiece.ground(line, NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12), color: LedgerUIPalette.well, radius: LedgerRound.small)
            let words = ImportWords(well, words: [title], identifier: "assistant-install-id")
            words.accessibilityLabel = LedgerUI.spoken([title.text ?? "", content.device])
            return words
        }
    }
}

/// The small print of a purchase, and where all of it is.
struct LedgerUIPilotTerms: LedgerUIFormContent {
    var text: String
    var terms: URL
    var privacy: URL

    func makeContentView() -> any UIView & UIContentView { TermsView(self) }

    private final class TermsView: LedgerUIFormContentView<LedgerUIPilotTerms> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let links = LedgerUI.stack([
                PilotPiece.link(String(localized: "使用条款"), content.terms, token: .ink, identifier: "assistant-terms"),
                PilotPiece.link(String(localized: "隐私政策"), content.privacy, token: .ink, identifier: "assistant-privacy"),
                LedgerUI.spacer(),
            ], axis: .horizontal, spacing: 16)
            links.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            pin(LedgerUI.stack([PilotPiece.words(content.text), links], spacing: 8), NSDirectionalEdgeInsets(top: 16, leading: 6, bottom: 0, trailing: 6))
        }
    }
}

// MARK: - Skills

/// How many skills are on, as one line over the list.
struct LedgerUISkillSummary: LedgerUIFormContent {
    var title: String
    var detail: String

    func makeContentView() -> any UIView & UIContentView { SummaryView(self) }

    private final class SummaryView: LedgerUIFormContentView<LedgerUISkillSummary> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = PilotPiece.words(content.title, LedgerType.title, .ink, weight: .semibold)
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let detail = PilotPiece.firm(PilotPiece.words(content.detail, lines: 1))
            let line = PilotPiece.start([title, detail], spacing: 8, alignment: .firstBaseline)
            pin(ImportWords(line, words: [title, detail], identifier: "ledger-agent-skills-summary"), .zero)
        }
    }
}

/// The page's own field for searching.
struct LedgerUISkillSearch: LedgerUIFormContent {
    var text: String
    var write: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SearchView(self) }

    private final class SearchView: LedgerUIFormContentView<LedgerUISkillSearch> {
        private let field = LedgerUISearchField(placeholder: String(localized: "搜索技能"), identifier: "ledger-agent-skills-query")

        override func build() {
            field.onChange = { [weak self] in self?.content.write.run($0) }
            pin(field, .zero)
        }

        override func fill() { field.show(content.text) }
    }
}

/// A skill: tapped to be read, and a switch for Pilot to use it.
struct LedgerUISkillRow: LedgerUIFormContent {
    var name: String
    var detail: String
    var source: String
    var symbol: String
    var on: Bool
    /// A hairline under it, from its words on.
    var ruled: Bool
    var read: LedgerUIFormAction<Void>
    var turn: LedgerUIFormAction<Bool>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUISkillRow> {
        private let press = ImportPress()
        private let title = UILabel()
        private let detail = UILabel()
        private var toggle: UISwitch!
        private let rule = LedgerUIWell(color: .ledgerThemed(.rule), radius: 0)
        private var words: UIView!
        private var tile: LedgerUIRowTile!

        // Its symbol and its source are the skill's own.
        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUISkillRow else { return false }
            return next.name == content.name && next.symbol == content.symbol && next.source == content.source
        }

        override func build() {
            title.numberOfLines = 1
            detail.numberOfLines = 2
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.setContentHuggingPriority(.required, for: .horizontal)
            tile = LedgerUIRowTile(content.symbol)
            let head = PilotPiece.start([title, PilotPiece.tag(content.source)], spacing: 6, alignment: .center)
            words = LedgerUI.stack([tile, PilotPiece.soft(LedgerUI.stack([head, detail], spacing: 3))], axis: .horizontal, spacing: 12, alignment: .top)
            press.hold(words)
            press.words = [title, detail]
            press.accessibilityIdentifier = "ledger-agent-skill-\(content.name)"
            press.tap = { [weak self] in self?.content.read.run(()) }
            toggle = LedgerUI.toggle(content.on, identifier: "ledger-agent-skill-toggle-\(content.name)", label: content.name) { [weak self] in self?.content.turn.run($0) }
            toggle.onTintColor = .ledgerThemed(.fill)
            let row = LedgerUI.stack([PilotPiece.soft(press), toggle], axis: .horizontal, spacing: 12, alignment: .center)
            pin(row, NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0), least: 20)
            rule.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 50),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor),
                rule.bottomAnchor.constraint(equalTo: bottomAnchor),
                rule.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }

        override func fill() {
            LedgerUI.set(title, content.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            // Two lines, and no more: the rest is where the skill is read.
            detail.lineBreakMode = .byTruncatingTail
            tile.setDimmed(!content.on)
            words.alpha = content.on ? 1 : 0.5
            if toggle.isOn != content.on { toggle.setOn(content.on, animated: window != nil) }
            rule.isHidden = !content.ruled
            press.accessibilityLabel = LedgerUI.spoken([content.name, content.source, content.detail])
            press.accessibilityHint = content.on ? nil : String(localized: "已关闭")
        }
    }
}

/// What a page is for, in a line or two, on a grey ground.
struct LedgerUIPilotNote: LedgerUIFormContent {
    var symbol: String
    var text: String

    func makeContentView() -> any UIView & UIContentView { NoteView(self) }

    private final class NoteView: LedgerUIFormContentView<LedgerUIPilotNote> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let icon = LedgerUI.symbol(content.symbol, size: 13, color: .ledgerThemed(.meta))
            let line = LedgerUI.stack([icon, PilotPiece.soft(PilotPiece.words(content.text, lineSpacing: 2))], axis: .horizontal, spacing: 10, alignment: .firstBaseline)
            pin(PilotPiece.ground(line, NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14), radius: LedgerRound.inset), .zero)
        }
    }
}

/// The skills that could not be read, and why.
struct LedgerUISkillProblems: LedgerUIFormContent {
    struct Problem: Equatable {
        var path: String
        var reason: String
    }

    var problems: [Problem]

    func makeContentView() -> any UIView & UIContentView { ProblemsView(self) }

    private final class ProblemsView: LedgerUIFormContentView<LedgerUISkillProblems> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let label = LedgerUISectionLabel(String(localized: "读不了的技能"), aside: "\(content.problems.count)")
            let lines = content.problems.map { problem in
                LedgerUI.stack([
                    LedgerUI.label(problem.path, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.ink)),
                    PilotPiece.words(problem.reason, LedgerType.note, .expense),
                ], spacing: 3)
            }
            let after = PilotPiece.words(String(localized: "这几份 SKILL.md 会被跳过，不影响 Pilot 回答。改好格式后回到这一页会重新读取。"))
            let card = PilotPiece.ground(LedgerUI.stack(lines + [after], spacing: 10), PilotPiece.even(14), radius: LedgerRound.inset)
            pin(LedgerUI.stack([label, card], spacing: 6), .zero)
        }
    }
}

/// What a page without anything on it says, or what it waits for.
struct LedgerUIPilotEmpty: LedgerUIFormContent {
    /// None while it is being waited for.
    var symbol: String?
    var title: String
    var text: String?

    func makeContentView() -> any UIView & UIContentView { EmptyNoteView(self) }

    private final class EmptyNoteView: LedgerUIFormContentView<LedgerUIPilotEmpty> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            guard let symbol = content.symbol else {
                let line = LedgerUI.stack([LedgerUISmallWheel(), PilotPiece.words(content.title)], axis: .horizontal, spacing: 10, alignment: .center)
                return pin(LedgerUI.stack([line], alignment: .center), NSDirectionalEdgeInsets(top: 80, leading: 0, bottom: 0, trailing: 0))
            }
            let words = [PilotPiece.words(content.title, LedgerType.body, .ink, weight: .medium)] + (content.text.map { [PilotPiece.words($0)] } ?? [])
            for label in words { label.textAlignment = .center }
            let icon = LedgerUI.symbol(symbol, size: 30, color: .ledgerThemed(.meta))
            pin(LedgerUI.stack([icon] + words, spacing: 10, alignment: .center), NSDirectionalEdgeInsets(top: 80, leading: 24, bottom: 0, trailing: 24))
        }
    }
}

/// The skill being read: its symbol, its name, where it is from and its size.
struct LedgerUISkillHead: LedgerUIFormContent {
    var name: String
    var source: String
    var size: String
    var symbol: String

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUISkillHead> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = PilotPiece.words(content.name, LedgerType.title, .ink, weight: .semibold)
            let under = LedgerUI.stack([PilotPiece.tag(content.source), PilotPiece.soft(PilotPiece.words(content.size))], axis: .horizontal, spacing: 6, alignment: .center)
            let text = PilotPiece.soft(LedgerUI.stack([title, under], spacing: 4))
            pin(LedgerUI.stack([LedgerUIRowTile(content.symbol, size: 44), text], axis: .horizontal, spacing: 12, alignment: .center), .zero)
        }
    }
}

/// A switch on a grey ground of its own.
struct LedgerUIPilotSwitch: LedgerUIFormContent {
    var id: String
    var title: String
    var on: Bool
    var turn: LedgerUIFormAction<Bool>

    func makeContentView() -> any UIView & UIContentView { SwitchView(self) }

    private final class SwitchView: LedgerUIFormContentView<LedgerUIPilotSwitch> {
        private var toggle: UISwitch!

        override func build() {
            let title = PilotPiece.soft(PilotPiece.words(content.title, LedgerType.body, .ink, weight: .medium))
            toggle = LedgerUI.toggle(content.on, identifier: content.id, label: content.title) { [weak self] in self?.content.turn.run($0) }
            toggle.onTintColor = .ledgerThemed(.fill)
            let line = LedgerUI.stack([title, toggle], axis: .horizontal, spacing: 8, alignment: .center)
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            pin(PilotPiece.ground(line, NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14), radius: LedgerRound.inset), .zero)
        }

        override func fill() {
            if toggle.isOn != content.on { toggle.setOn(content.on, animated: window != nil) }
        }
    }
}

/// A skill's text as it is in the ledger, which can be selected.
struct LedgerUISkillText: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { TextView(self) }

    private final class TextView: LedgerUIFormContentView<LedgerUISkillText> {
        private let words = LedgerAgentRowText()

        override func build() {
            let label = LedgerUISectionLabel(String(localized: "指令内容"))
            pin(LedgerUI.stack([label, PilotPiece.ground(words, PilotPiece.even(14), radius: LedgerRound.inset)], spacing: 6), .zero)
        }

        override func fill() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            words.attributedText = NSAttributedString(string: content.text, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink), .paragraphStyle: paragraph,
            ])
        }
    }
}

// MARK: - Cards

/// A card's title after its symbol.
struct LedgerUIPilotHead: LedgerUIFormContent {
    var symbol: String
    var token = LedgerThemeToken.ink
    /// The symbol grows with the title; else it is as large as the system's text.
    var level = true
    var title: String

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIPilotHead> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let size = content.level ? LedgerUI.font(LedgerType.body).pointSize : UIFont.preferredFont(forTextStyle: .body).pointSize
            let icon = LedgerUI.symbol(content.symbol, size: size, weight: content.level ? .semibold : .regular, color: .ledgerThemed(content.token))
            let title = PilotPiece.soft(PilotPiece.words(content.title, LedgerType.body, .ink, weight: .semibold))
            pin(LedgerUI.stack([icon, title], axis: .horizontal, spacing: 8, alignment: content.level ? .firstBaseline : .center), .zero)
        }
    }
}

/// The card's main button; its words stay beside the wheel while it is at work.
struct LedgerUIPilotGo: LedgerUIFormContent {
    var id: String
    var title: String
    var busy = false
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { GoView(self) }

    private final class GoView: LedgerUIFormContentView<LedgerUIPilotGo> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let press = PilotPiece.capsule(content.id, content.title, busy: content.busy, enabled: !content.busy, color: .ledgerThemed(.fill),
                                           token: .onFill, height: 48) { [weak self] in self?.content.tap.run(()) }
            // It does nothing for now, and looks no different.
            press.alpha = 1
            pin(press, .zero)
        }
    }
}

/// Who gets the conversation, what is sent, and the policy.
struct LedgerUIPilotConsent: LedgerUIFormContent {
    var recipient: String
    var builtin: Bool

    func makeContentView() -> any UIView & UIContentView { ConsentView(self) }

    private final class ConsentView: LedgerUIFormContentView<LedgerUIPilotConsent> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let line = UILabel()
            line.numberOfLines = 0
            line.attributedText = recipient()
            let points = LedgerUI.stack(LedgerAIConsentCopy.points(builtin: content.builtin).map { point($0.symbol, $0.text) }, spacing: 6)
            let privacy = PilotPiece.link(String(localized: "隐私政策"), LedgerAIConsentCopy.privacyURL, token: .fill)
            pin(LedgerUI.stack([line, points, PilotPiece.leading(privacy)], spacing: 12), .zero)
        }

        /// Who the questions go to, the name a step heavier than the rest.
        private func recipient() -> NSAttributedString {
            let markdown = LedgerAIConsentCopy.recipientLine(content.recipient)
            let parsed = (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
            let line = NSMutableAttributedString()
            for run in parsed.runs {
                let strong = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                line.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: [
                    .font: LedgerUI.font(LedgerType.body, strong ? .semibold : .regular), .foregroundColor: UIColor.ledgerThemed(.ink),
                ]))
            }
            return line
        }

        /// A line as tall as its symbol where that is the taller.
        private func point(_ symbol: String, _ text: String) -> UIView {
            let icon = LedgerUI.symbol(symbol, size: 13, color: .ledgerThemed(.meta))
            icon.contentMode = .center
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            return LedgerUI.stack([icon, PilotPiece.words(text, LedgerType.note, .secondary)], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
        }
    }
}
#endif
