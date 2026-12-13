#if os(iOS)
import Combine
import UIKit

// What the assistant's page shows in place of the conversation, drawn by
// UIKit: the intro before a model is set up, the consent before the first
// question, and the lock without a purchase. Each is a scrolling column under
// the page's bar, and the intro and the lock dock their buttons at the foot.

/// A page of its own under the bar: a scrolling column, and the buttons
/// docked over its foot (glass on iOS 26, the page fill under a rule before
/// it), with the column's end clear of them.
@MainActor
class LedgerAgentStatePage: UIView {
    let scroll = UIScrollView()
    let column = UIStackView()
    private let dock: UIView?
    private let dockStack = UIStackView()
    private var dockBottom: NSLayoutConstraint?
    private var columnInsets: [NSLayoutConstraint] = []
    private var insets = UIEdgeInsets.zero
    private let margin: CGFloat

    /// `margin` is the column's own inset from the sides.
    init(margin: CGFloat, docked buttons: [UIButton]) {
        self.margin = margin
        if buttons.isEmpty {
            dock = nil
        } else if #available(iOS 26.0, *) {
            let glass = UIVisualEffectView(effect: UIGlassEffect())
            glass.cornerConfiguration = .corners(radius: .fixed(LedgerGlass.dockRadius))
            dock = glass
        } else {
            let flat = UIView()
            flat.backgroundColor = .ledgerThemed(.page)
            let rule = UIView()
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.translatesAutoresizingMaskIntoConstraints = false
            flat.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: flat.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: flat.trailingAnchor),
                rule.topAnchor.constraint(equalTo: flat.topAnchor),
                rule.heightAnchor.constraint(equalToConstant: 1),
            ])
            dock = flat
        }
        super.init(frame: .zero)
        backgroundColor = .clear

        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.automaticallyAdjustsScrollIndicatorInsets = false
        // What scrolls under the bar blurs away, as the conversation does.
        if #available(iOS 26.0, *) { scroll.topEdgeEffect.style = .soft }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        column.axis = .vertical
        column.alignment = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(column)
        columnInsets = [
            column.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: margin),
            column.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -margin),
        ]
        NSLayoutConstraint.activate(columnInsets + [
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * margin),
        ])

        guard let dock else { return }
        dockStack.axis = .vertical
        dockStack.spacing = 8
        for button in buttons { dockStack.addArrangedSubview(button) }
        dockStack.translatesAutoresizingMaskIntoConstraints = false
        dock.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dock)
        let content = (dock as? UIVisualEffectView)?.contentView ?? dock
        content.addSubview(dockStack)
        // On glass the panel floats 12pt in from the sides and 4pt over the
        // foot; the flat bar runs edge to edge.
        let floating = LedgerGlass.isAvailable
        let side: CGFloat = floating ? 12 : 0
        let bottom = dock.bottomAnchor.constraint(equalTo: bottomAnchor)
        dockBottom = bottom
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            dock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            bottom,
            dockStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            dockStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            dockStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            dockStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// The page's safe area: under the bar, over the tab bar, and the sides.
    func setInsets(_ insets: UIEdgeInsets) {
        guard insets != self.insets else { return }
        self.insets = insets
        columnInsets[0].constant = margin + insets.left
        columnInsets[1].constant = -margin - insets.right
        if let dock {
            let floating = LedgerGlass.isAvailable
            dockBottom?.constant = -insets.bottom - (floating ? 4 : 0)
            // The flat bar's fill reaches the screen's foot.
            if !floating { dock.layoutMargins.bottom = insets.bottom }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var bottom = insets.bottom
        if let dock {
            // 12pt of clear space above the panel, so the column's end rests
            // that far over the glass rather than touching it.
            bottom = max(bottom, bounds.height - dock.frame.minY) + 12
        }
        let inset = UIEdgeInsets(top: insets.top, left: 0, bottom: bottom, right: 0)
        if scroll.contentInset != inset {
            let atTop = scroll.contentOffset.y <= -scroll.contentInset.top
            scroll.contentInset = inset
            scroll.verticalScrollIndicatorInsets = inset
            if atTop { scroll.contentOffset.y = -inset.top }
        }
    }

    // MARK: Pieces

    static func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor,
                      lineSpacing: CGFloat = 0, tracking: CGFloat = 0) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: LedgerAgentRowType.font(size, weight), .foregroundColor: color,
            .paragraphStyle: paragraph, .kern: tracking,
        ])
        return label
    }

    /// A full-width capsule: solid ink for the main action, quiet grey text
    /// for the others.
    static func button(_ title: String, primary: Bool, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        let color: UIColor = primary ? .ledgerThemed(.page) : .ledgerThemed(.secondary)
        configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(15, .medium), .foregroundColor: color,
        ]))
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)
        configuration.background.backgroundColor = primary ? .ledgerThemed(.ink) : .clear
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration)
        button.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.75 : 1 }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        return button
    }

    /// A symbol and a few lines of text, the symbol centred on the first line.
    static func point(_ symbol: String, _ text: String, symbolSize: CGFloat, symbolColor: UIColor, symbolWidth: CGFloat,
                      textSize: CGFloat, textColor: UIColor, spacing: CGFloat) -> UIView {
        let label = label(text, size: textSize, color: textColor)
        let icon = UIImageView(image: LedgerAgentRowType.symbol(symbol, size: symbolSize))
        icon.tintColor = symbolColor
        icon.contentMode = .center
        icon.isAccessibilityElement = false
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = spacing
        row.alignment = .top
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: symbolWidth),
            icon.heightAnchor.constraint(equalToConstant: ceil(LedgerAgentRowType.font(textSize).lineHeight)),
        ])
        return row
    }

    /// A gap above `view` in the column.
    func add(_ view: UIView, after gap: CGFloat = 0) {
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(gap, after: last) }
        column.addArrangedSubview(view)
    }
}

// MARK: - The intro

/// First use: what the assistant can do and what it sends, before any key.
@MainActor
final class LedgerAgentIntroPage: LedgerAgentStatePage {
    private static var abilities: [(String, String)] {
        [
            (String(localized: "汇总"), String(localized: "某段时间的收入、支出和分类")),
            (String(localized: "搜索流水"), String(localized: "按商户、账户、标签、日期找交易")),
            (String(localized: "BQL 查询"), String(localized: "分组、排序、自定义统计")),
            (String(localized: "账户"), String(localized: "账户名称、别名和币种")),
            (String(localized: "改账"), String(localized: "改分类、补记漏记、删重复；校验通过就写入，可以撤销")),
            (String(localized: "附件对账"), String(localized: "上传 CSV、Excel、PDF 或截图，和账本逐笔核对")),
            (String(localized: "记忆"), String(localized: "记住你的偏好和常用账户，只存在本机")),
        ]
    }

    init(onSetUp: @escaping () -> Void) {
        let setUp = Self.button(String(localized: "设置模型与 Key"), primary: true, action: onSetUp)
        setUp.accessibilityIdentifier = "ledger-agent-setup"
        super.init(margin: 20, docked: [setUp])

        let top = UIView()
        top.heightAnchor.constraint(equalToConstant: 24).isActive = true
        add(top)
        add(Self.label(String(localized: "用对话查询账本"), size: 24, weight: .semibold, color: .label))
        add(Self.label(String(localized: "问收支、余额或某一笔流水。助手在本机读取账本，再把查询结果发给你选的模型。"),
                       size: 15, color: .secondaryLabel, lineSpacing: 3), after: 10)
        // The section label sits at the foot of its 28pt line.
        let section = UIView()
        let heading = Self.label(String(localized: "它能做什么"), size: 12.5, weight: .medium, color: .secondaryLabel, tracking: 0.375)
        heading.accessibilityTraits = .header
        heading.translatesAutoresizingMaskIntoConstraints = false
        section.addSubview(heading)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo: section.trailingAnchor),
            heading.bottomAnchor.constraint(equalTo: section.bottomAnchor),
            heading.topAnchor.constraint(greaterThanOrEqualTo: section.topAnchor),
            section.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        add(section, after: 26)
        for (title, detail) in Self.abilities { add(Self.ability(title, detail)) }
        let band = UIView()
        band.backgroundColor = .ledgerThemed(.sunken)
        band.layer.cornerRadius = 22
        band.layer.cornerCurve = .continuous
        let note = Self.label(String(localized: "改账时先改一份草稿，校验通过后直接写入，每次都是一个可以撤销的提交；删除文件或大量删改会先请你确认。需要你自己的模型 API Key，费用记在你的模型账户上。"),
                              size: 13, color: .secondaryLabel, lineSpacing: 2)
        note.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(note)
        NSLayoutConstraint.activate([
            note.leadingAnchor.constraint(equalTo: band.leadingAnchor, constant: 16),
            note.trailingAnchor.constraint(equalTo: band.trailingAnchor, constant: -16),
            note.topAnchor.constraint(equalTo: band.topAnchor, constant: 14),
            note.bottomAnchor.constraint(equalTo: band.bottomAnchor, constant: -14),
        ])
        add(band, after: 20)
        let foot = UIView()
        foot.heightAnchor.constraint(equalToConstant: 24).isActive = true
        add(foot)
    }

    required init?(coder: NSCoder) { nil }

    /// One ability: its name over a line of detail, at least 52pt tall, with
    /// a rule under it.
    private static func ability(_ title: String, _ detail: String) -> UIView {
        let row = UIView()
        let text = UIStackView(arrangedSubviews: [label(title, size: 15, color: .label),
                                                  label(detail, size: 12.5, color: .secondaryLabel)])
        text.axis = .vertical
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isAccessibilityElement = true
        text.accessibilityLabel = "\(title)，\(detail)"
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.rule)
        rule.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(text)
        row.addSubview(rule)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            rule.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
        ])
        return row
    }
}

// MARK: - The consent

/// Asked once per recipient before the first question goes to a model
/// (`LedgerAIConsentCopy`): what leaves the device, who receives it, and
/// that the ledger itself stays here. Agreeing makes the settings ready, which
/// starts whatever was waiting.
@MainActor
final class LedgerAgentConsentPage: LedgerAgentStatePage {
    private let settings = LedgerAgentSettings.shared
    private let onChangeModel: () -> Void
    private let card = UIStackView()
    private var shown: (recipient: String, builtin: Bool)?

    init(onChangeModel: @escaping () -> Void) {
        self.onChangeModel = onChangeModel
        super.init(margin: 16, docked: [])
        card.axis = .vertical
        card.spacing = 12
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        card.backgroundColor = .ledgerThemed(.sunken)
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.accessibilityIdentifier = "ai-consent"
        let top = UIView()
        top.heightAnchor.constraint(equalToConstant: 24).isActive = true
        add(top)
        add(card)
        apply()
    }

    required init?(coder: NSCoder) { nil }

    /// Drawn again when who receives the conversation changes.
    func apply() {
        let now = (settings.consentRecipient, settings.usesBuiltinService)
        if let shown, shown == now { return }
        shown = now
        for view in card.arrangedSubviews { view.removeFromSuperview() }

        let hand = UIImageView(image: LedgerAgentRowType.symbol("hand.raised.fill", size: 17))
        hand.tintColor = .ledgerThemed(.secondary)
        hand.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [
            hand, Self.label(LedgerAIConsentCopy.title, size: 17, weight: .semibold, color: .label),
        ])
        header.spacing = 8
        header.alignment = .center
        card.addArrangedSubview(header)

        let recipient = UILabel()
        recipient.numberOfLines = 0
        recipient.attributedText = Self.bolded(LedgerAIConsentCopy.recipientLine(now.0), size: 15)
        card.addArrangedSubview(recipient)

        let points = UIStackView(arrangedSubviews: LedgerAIConsentCopy.points(builtin: now.1).map {
            Self.point($0.symbol, $0.text, symbolSize: 13, symbolColor: .secondaryLabel, symbolWidth: 18,
                       textSize: 13.5, textColor: .ledgerThemed(.secondary), spacing: 8)
        })
        points.axis = .vertical
        points.spacing = 6
        card.addArrangedSubview(points)

        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(String(localized: "隐私政策"), attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(13), .foregroundColor: UIColor.label,
        ]))
        configuration.contentInsets = .zero
        let privacy = UIButton(configuration: configuration)
        privacy.contentHorizontalAlignment = .leading
        privacy.accessibilityTraits = .link
        privacy.addAction(UIAction { _ in UIApplication.shared.open(LedgerAIConsentView.privacyURL) }, for: .touchUpInside)
        card.addArrangedSubview(privacy)

        let settings = self.settings
        let agree = Self.button(String(localized: "同意并继续"), primary: true) { settings.grantAIConsent() }
        agree.accessibilityIdentifier = "ai-consent-agree"
        card.addArrangedSubview(agree)
        let change = Self.button(String(localized: "换一个模型服务"), primary: false) { [weak self] in self?.onChangeModel() }
        card.addArrangedSubview(change)
        card.setCustomSpacing(12, after: agree)
    }

    /// Markdown's `**bold**` in the line's font.
    private static func bolded(_ markdown: String, size: CGFloat) -> NSAttributedString {
        let parsed = (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
        let output = NSMutableAttributedString()
        for run in parsed.runs {
            let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: [
                .font: LedgerAgentRowType.font(size, bold ? .bold : .regular), .foregroundColor: UIColor.label,
            ]))
        }
        return output
    }
}

// MARK: - The lock

/// The assistant's page while it is locked: what is locked and why, and the
/// way to the purchase page. Shown in place of the chat, so nothing the user
/// typed or saved is lost; an own key already saved stays where it is.
@MainActor
final class LedgerAgentLockedPage: LedgerAgentStatePage {
    private let settings = LedgerAgentSettings.shared
    private let message: UILabel
    private let builtin: UIButton
    private let card = LedgerAgentCardSurface()

    init(onUnlock: @escaping () -> Void) {
        message = Self.label("", size: 15, color: .ledgerThemed(.secondary), lineSpacing: 3)
        let unlock = Self.button(String(localized: "查看购买方案"), primary: true, action: onUnlock)
        unlock.accessibilityIdentifier = "ledger-agent-unlock"
        let settings = LedgerAgentSettings.shared
        builtin = Self.button(String(localized: "改用内置模型试用"), primary: false) {
            settings.select(provider: LedgerBuiltinModel.provider)
        }
        builtin.accessibilityIdentifier = "ledger-agent-use-builtin"
        super.init(margin: 20, docked: [unlock, builtin])
        accessibilityIdentifier = "ledger-agent-locked"

        let well = UIView()
        well.backgroundColor = .ledgerThemed(.ink)
        well.layer.cornerRadius = 52 * 0.3
        well.layer.cornerCurve = .continuous
        let lock = UIImageView(image: UIImage(systemName: "lock.open",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 52 * 0.48)))
        lock.tintColor = .ledgerThemed(.page)
        lock.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(lock)
        well.translatesAutoresizingMaskIntoConstraints = false
        let wellRow = UIView()
        wellRow.addSubview(well)
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 52),
            well.heightAnchor.constraint(equalToConstant: 52),
            well.leadingAnchor.constraint(equalTo: wellRow.leadingAnchor),
            well.topAnchor.constraint(equalTo: wellRow.topAnchor, constant: 28),
            well.bottomAnchor.constraint(equalTo: wellRow.bottomAnchor),
            lock.centerXAnchor.constraint(equalTo: well.centerXAnchor),
            lock.centerYAnchor.constraint(equalTo: well.centerYAnchor),
        ])
        add(wellRow)
        add(Self.label(String(localized: "解锁 BeanPilot 助手"), size: 24, weight: .semibold, color: .label), after: 16)
        message.accessibilityIdentifier = "ledger-agent-locked-message"
        add(message, after: 10)

        let lines = UIStackView(arrangedSubviews: [
            ("checkmark.circle", String(localized: "记账、报表、导入、分类、账户和同步一直免费")),
            ("sparkles", String(localized: "买断：解锁助手和自己的 API Key")),
            ("arrow.triangle.2.circlepath", String(localized: "订阅：再加每月内置模型额度")),
        ].map { symbol, text in
            Self.point(symbol, text, symbolSize: 13, symbolColor: .label, symbolWidth: 20,
                       textSize: 13, textColor: .ledgerThemed(.secondary), spacing: 10)
        })
        lines.axis = .vertical
        lines.spacing = 2 + 12
        lines.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(lines)
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            lines.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            lines.topAnchor.constraint(equalTo: card.topAnchor, constant: 14 + 6),
            lines.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14 - 6),
        ])
        add(card, after: 22)
        let foot = UIView()
        foot.heightAnchor.constraint(equalToConstant: 24).isActive = true
        add(foot)
        apply()
    }

    required init?(coder: NSCoder) { nil }

    /// The message and the way back to the built-in model follow the access.
    func apply() {
        let text: String = switch settings.access {
        case .trial:
            String(localized: "自己的 API Key 需要买断或订阅。你也可以改用内置模型，用试用额度继续。")
        default:
            LedgerBuiltinModel.isAvailable
                ? String(localized: "试用额度已用完。买断或订阅后继续使用助手，也可以用自己的 API Key。")
                : String(localized: "买断或订阅后使用助手，也可以用自己的 API Key。")
        }
        if message.text != text {
            message.attributedText = Self.label(text, size: 15, color: .ledgerThemed(.secondary), lineSpacing: 3).attributedText
        }
        // A trial user who picked their own key can go back to the built-in model.
        var offersBuiltin = false
        if case .trial = settings.access, settings.catalog.provider(LedgerBuiltinModel.provider) != nil { offersBuiltin = true }
        builtin.isHidden = !offersBuiltin
    }
}

/// A card's ground (`LedgerCardPalette.surface`): white on the light page
/// with a soft two-layer shadow, the raised dark tone without one at night.
@MainActor
final class LedgerAgentCardSurface: UIView {
    private let near = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0x15 / 255, green: 0x15 / 255, blue: 0x17 / 255, alpha: 1) : .white }
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 4)
        near.shadowColor = UIColor.black.cgColor
        near.shadowRadius = 0.5
        near.shadowOffset = CGSize(width: 0, height: 1)
        near.cornerRadius = 20
        near.cornerCurve = .continuous
        layer.insertSublayer(near, at: 0)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerAgentCardSurface, _) in view.paint() }
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        near.frame = bounds
        near.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 20).cgPath
        layer.shadowPath = near.shadowPath
    }

    private func paint() {
        let light = traitCollection.userInterfaceStyle != .dark
        layer.shadowOpacity = light ? 0.04 : 0
        near.shadowOpacity = light ? 0.04 : 0
        near.backgroundColor = backgroundColor?.resolvedColor(with: traitCollection).cgColor
    }
}
#endif
