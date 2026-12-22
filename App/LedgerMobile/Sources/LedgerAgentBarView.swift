#if os(iOS)
import UIKit

/// Pilot's bar, drawn by UIKit: round buttons, no heading, a conversation's
/// name between them as FlowDown centres it. In a compact width history sits
/// on the left as the drawer it opens does (and a back chevron before it on a
/// pushed page); 新对话 and the menu share one glass capsule on the right once
/// the conversation has begun, and the close button joins them when the
/// assistant is a full-screen sheet.
///
/// In a regular width the left edge is the split view's sidebar's: its
/// `sidebar.left` button brings a folded sidebar back, as every other page's
/// bar does, and history (the conversation column on the right there, not a
/// drawer) moves into the capsule on the right as `sidebar.right`, over the
/// column it shows and hides.
///
/// On a Mac, as the window's split view's root page, the title and the
/// buttons sit in the window's toolbar beside the sidebar's (`hidesRow`): the
/// bar keeps only the room over the safe area, so the page has one row of
/// controls, not two stacked ones.
///
/// On iOS 26 the controls are glass and the list scrolls under the bar through
/// the system's scroll-edge effect; before it the bar is the page's own colour
/// over a flat list.
@MainActor
final class LedgerAgentBarView: UIView {
    struct State: Equatable {
        var showsBack = false
        var showsHistory = false
        /// A regular width: history in the capsule on the right, with a
        /// clock, and the row where the system's bar puts its own.
        var regular = false
        /// The button that shows the folded split-view sidebar.
        var showsSidebar = false
        var title: String?
        var showsNew = false
        var showsClose = false
        /// The window's toolbar holds the title and the buttons (a Mac):
        /// the bar draws no row.
        var hidesRow = false
        /// Said under the row while the ledger is read-only.
        var notice: String?
    }

    static let contentHeight: CGFloat = 52

    var onBack: () -> Void = {}
    var onHistory: () -> Void = {}
    var onShowSidebar: () -> Void = {}
    var onNew: () -> Void = {}
    var onClose: () -> Void = {}
    /// What the menu holds, asked each time it opens.
    var menuItems: () -> [UIMenuElement] = { [] }

    private let backButton = UIButton(type: .system)
    private let historyButton = UIButton(type: .system)
    /// History in the capsule on the right, in a regular width.
    private let trailingHistoryButton = UIButton(type: .system)
    private let sidebarButton = UIButton(type: .system)
    /// Back, the sidebar's button and history, on the left.
    private let leadingStack = UIStackView()
    private let newButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    /// The same line `LedgerReadOnlyNotice` draws under the other pages' bars.
    private let noticeLabel = UILabel()
    private var noticeHeight: CGFloat = 0
    private var noticeLeading: NSLayoutConstraint!
    private var noticeTrailing: NSLayoutConstraint!
    private let cluster = UIView()
    private let clusterStack = UIStackView()
    private var clusterBackground: UIView?
    private var heightConstraint: NSLayoutConstraint!
    private var state = State()
    private var topInset: CGFloat = 0
    private let scrollEdge: AnyObject?

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            scrollEdge = UIScrollEdgeElementContainerInteraction()
        } else {
            scrollEdge = nil
        }
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { nil }

    /// The list that scrolls under the bar.
    func attach(scrollView: UIScrollView) {
        if #available(iOS 26.0, *), let interaction = scrollEdge as? UIScrollEdgeElementContainerInteraction {
            interaction.scrollView = scrollView
            interaction.edge = .top
        }
    }

    /// The sides the controls keep to: on iPad the split view's sidebar holds
    /// the leading edge of the page.
    func setSideInsets(left: CGFloat, right: CGFloat) {
        rowLeading?.constant = left
        rowTrailing?.constant = -right
        noticeLeading.constant = left + 20
        noticeTrailing.constant = -right - 20
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitNotice()
    }

    /// The notice wraps, so its room follows the bar's width.
    private func fitNotice() {
        let width = bounds.width - noticeLeading.constant + noticeTrailing.constant
        let height = state.notice == nil || width <= 0 ? 0
            : ceil(noticeLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height) + 16
        guard height != noticeHeight else { return }
        noticeHeight = height
        placeRow()
        setTopInset(topInset)
        superview?.setNeedsLayout()
    }

    private func placeRow() {
        rowBottom.constant = (state.regular && LedgerGlass.isAvailable ? -8 : 0) - noticeHeight
    }

    private var rowLeading: NSLayoutConstraint?
    private var rowHeight: NSLayoutConstraint!
    private var rowBottom: NSLayoutConstraint!
    private var leadingInset: NSLayoutConstraint!
    private var rowTrailing: NSLayoutConstraint?

    /// The bar's own height: the status bar's room and the 52pt row.
    func setTopInset(_ inset: CGFloat) {
        topInset = inset
        let height = inset + rowRoom
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }

    /// The room the row takes under the safe area: none when the window's
    /// toolbar holds the controls.
    var rowRoom: CGFloat { (state.hidesRow ? 0 : Self.contentHeight) + noticeHeight }

    // MARK: Building

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false
        // Before iOS 26 the bar is the page's colour under its controls.
        backgroundColor = LedgerGlass.isAvailable ? .clear : .ledgerThemed(.page)
        accessibilityIdentifier = "ledger-agent-bar"
        if #available(iOS 26.0, *), let interaction = scrollEdge as? UIScrollEdgeElementContainerInteraction {
            addInteraction(interaction)
        }
        heightConstraint = heightAnchor.constraint(equalToConstant: Self.contentHeight)
        heightConstraint.isActive = true

        configureCircle(backButton, symbol: "chevron.left", size: 18, label: String(localized: "返回上一页"),
                        identifier: "ledger-agent-back", glass: LedgerGlass.isAvailable, plainDisc: false)
        backButton.addAction(UIAction { [weak self] _ in self?.onBack() }, for: .touchUpInside)
        configureCircle(historyButton, symbol: "sidebar.left", size: 17, label: String(localized: "历史对话"),
                        identifier: "ledger-agent-history", glass: LedgerGlass.isAvailable, plainDisc: !LedgerGlass.isAvailable)
        historyButton.addAction(UIAction { [weak self] _ in self?.onHistory() }, for: .touchUpInside)
        configureCircle(trailingHistoryButton, symbol: "sidebar.right", size: 17,
                        label: String(localized: "历史对话"), identifier: "ledger-agent-history", glass: false,
                        plainDisc: !LedgerGlass.isAvailable)
        trailingHistoryButton.addAction(UIAction { [weak self] _ in self?.onHistory() }, for: .touchUpInside)
        // The same button, name and place as on every other page of a
        // regular width (`LedgerSidebarToggle`).
        configureCircle(sidebarButton, symbol: "sidebar.left", size: 17, label: String(localized: "显示边栏"),
                        identifier: "ledger-sidebar-toggle", glass: LedgerGlass.isAvailable,
                        plainDisc: !LedgerGlass.isAvailable, diameter: LedgerGlass.isAvailable ? 44 : nil)
        // The glyph a system bar button draws (17pt, large scale, regular).
        sidebarButton.configuration?.preferredSymbolConfigurationForImage =
            UIImage.SymbolConfiguration(pointSize: 17, weight: .regular, scale: .large)
        sidebarButton.addAction(UIAction { [weak self] _ in self?.onShowSidebar() }, for: .touchUpInside)

        configureCircle(newButton, symbol: "square.and.pencil", size: 17, label: String(localized: "新对话"),
                        identifier: "ledger-agent-new", glass: false, plainDisc: !LedgerGlass.isAvailable)
        newButton.addAction(UIAction { [weak self] _ in self?.onNew() }, for: .touchUpInside)
        configureCircle(moreButton, symbol: "ellipsis", size: 17, label: String(localized: "更多"),
                        identifier: "ledger-agent-more", glass: false, plainDisc: !LedgerGlass.isAvailable)
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.menuItems() ?? [])
        }])
        configureCircle(closeButton, symbol: "xmark", size: 17, label: String(localized: "关闭"),
                        identifier: "ledger-agent-close", glass: false, plainDisc: !LedgerGlass.isAvailable)
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose() }, for: .touchUpInside)

        titleLabel.font = .systemFont(ofSize: LedgerType.body, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .center
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "ledger-agent-title"
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Nothing shows until `apply` says so.
        for view in [backButton, sidebarButton, historyButton, trailingHistoryButton, titleLabel, newButton, closeButton] {
            view.isHidden = true
        }

        // The trailing controls share one capsule on iOS 26; before it they
        // are separate discs 8pt apart.
        clusterStack.axis = .horizontal
        clusterStack.spacing = LedgerGlass.isAvailable ? 0 : 8
        clusterStack.alignment = .center
        clusterStack.translatesAutoresizingMaskIntoConstraints = false
        for button in [trailingHistoryButton, newButton, moreButton, closeButton] { clusterStack.addArrangedSubview(button) }
        cluster.translatesAutoresizingMaskIntoConstraints = false
        let host: UIView
        if #available(iOS 26.0, *) {
            let glass = UIVisualEffectView(effect: UIGlassEffect())
            glass.cornerConfiguration = .capsule()
            glass.translatesAutoresizingMaskIntoConstraints = false
            cluster.addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: cluster.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: cluster.trailingAnchor),
                glass.topAnchor.constraint(equalTo: cluster.topAnchor),
                glass.bottomAnchor.constraint(equalTo: cluster.bottomAnchor),
            ])
            clusterBackground = glass
            host = glass.contentView
        } else {
            host = cluster
        }
        host.addSubview(clusterStack)
        let inset: CGFloat = LedgerGlass.isAvailable ? 2 : 0
        NSLayoutConstraint.activate([
            clusterStack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: inset),
            clusterStack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -inset),
            clusterStack.topAnchor.constraint(equalTo: host.topAnchor),
            clusterStack.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            cluster.heightAnchor.constraint(equalToConstant: LedgerGlass.controlHeight),
        ])

        leadingStack.axis = .horizontal
        leadingStack.spacing = 8
        leadingStack.alignment = .center
        for button in [backButton, sidebarButton, historyButton] { leadingStack.addArrangedSubview(button) }
        noticeLabel.font = .systemFont(ofSize: LedgerType.note)
        noticeLabel.textColor = .ledgerThemed(.secondary)
        noticeLabel.numberOfLines = 0
        noticeLabel.accessibilityIdentifier = "ledger-read-only-notice"
        noticeLabel.isHidden = true
        for view in [leadingStack, titleLabel, cluster, noticeLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The row sits under the status bar's room, 52pt tall.
        let row = UILayoutGuide()
        addLayoutGuide(row)
        let centered = titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        centered.priority = .defaultHigh
        let leading = row.leadingAnchor.constraint(equalTo: leadingAnchor)
        let trailing = row.trailingAnchor.constraint(equalTo: trailingAnchor)
        rowLeading = leading
        rowTrailing = trailing
        rowBottom = row.bottomAnchor.constraint(equalTo: bottomAnchor)
        rowHeight = row.heightAnchor.constraint(equalToConstant: Self.contentHeight)
        leadingInset = leadingStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 18)
        noticeLeading = noticeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)
        noticeTrailing = noticeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
        NSLayoutConstraint.activate([
            noticeLeading,
            noticeTrailing,
            noticeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            leading,
            trailing,
            rowBottom,
            rowHeight,

            // The 40pt circle sits in a 44pt touch area 16pt from the edge.
            leadingInset,
            leadingStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            cluster.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            cluster.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            titleLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            centered,
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingStack.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: cluster.leadingAnchor, constant: -8),
        ])
    }

    private func configureCircle(_ button: UIButton, symbol: String, size: CGFloat, label: String, identifier: String,
                                 glass: Bool, plainDisc: Bool, diameter: CGFloat? = nil) {
        var configuration: UIButton.Configuration
        if glass, #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .plain()
        }
        configuration.image = UIImage(systemName: symbol)
        // The medium scale SwiftUI draws a symbol at for the same font size;
        // a button's own default drew it a size larger.
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: size, weight: .medium,
                                                                                          scale: .medium)
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        if plainDisc {
            configuration.background.backgroundColor = .ledgerThemed(.sunken)
            configuration.background.cornerRadius = 20
        }
        button.configuration = configuration
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.translatesAutoresizingMaskIntoConstraints = false
        // 40pt to the eye, 44pt to the finger.
        let visible: CGFloat = diameter ?? (glass || plainDisc ? 40 : 44)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: visible),
            button.heightAnchor.constraint(equalToConstant: visible),
        ])
    }

    // MARK: State

    func apply(_ new: State) {
        guard new != state else { return }
        let old = state
        state = new
        backButton.isHidden = !new.showsBack
        sidebarButton.isHidden = !new.showsSidebar
        historyButton.isHidden = !new.showsHistory || new.regular
        trailingHistoryButton.isHidden = !new.showsHistory || !new.regular
        // iPad's Liquid Glass bar (iOS 26): a 44pt row 8pt above the bottom
        // of ours, its leading button 44pt wide 10pt from the edge. The
        // sidebar's button matches the one every other page has there.
        let matchesSystem = new.regular && LedgerGlass.isAvailable
        rowHeight.constant = matchesSystem ? 44 : Self.contentHeight
        placeRow()
        leadingInset.constant = matchesSystem ? 10 : 18
        titleLabel.isHidden = new.title == nil
        titleLabel.text = new.title
        closeButton.isHidden = !new.showsClose
        if old.notice != new.notice {
            noticeLabel.isHidden = new.notice == nil
            noticeLabel.attributedText = new.notice.map { text in
                let line = NSMutableAttributedString()
                if let lock = UIImage(systemName: "lock")?.withTintColor(.ledgerThemed(.secondary)) {
                    line.append(NSAttributedString(attachment: NSTextAttachment(image: lock)))
                    line.append(NSAttributedString(string: " "))
                }
                line.append(NSAttributedString(string: text))
                line.addAttributes([.font: UIFont.systemFont(ofSize: LedgerType.note),
                                    .foregroundColor: UIColor.ledgerThemed(.secondary)],
                                   range: NSRange(location: 0, length: line.length))
                return line
            }
            noticeLabel.accessibilityLabel = new.notice
            fitNotice()
        }
        if old.hidesRow != new.hidesRow {
            for view in [leadingStack, cluster] { view.isHidden = new.hidesRow }
            setTopInset(topInset)
        }
        if new.hidesRow { titleLabel.isHidden = true }
        if old.showsNew != new.showsNew {
            let change = {
                self.newButton.isHidden = !new.showsNew
                self.newButton.alpha = new.showsNew ? 1 : 0
                self.newButton.transform = new.showsNew ? .identity : CGAffineTransform(scaleX: 0.6, y: 0.6)
                self.layoutIfNeeded()
            }
            if window == nil || UIAccessibility.isReduceMotionEnabled {
                change()
            } else {
                if new.showsNew {
                    newButton.isHidden = false
                    newButton.alpha = 0
                    newButton.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
                }
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState], animations: change) { _ in
                    if !new.showsNew { self.newButton.isHidden = true }
                }
            }
        } else {
            newButton.isHidden = !new.showsNew
        }
        if new.title != old.title, old.title != nil, new.title != nil, window != nil, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: titleLabel, duration: 0.2, options: .transitionCrossDissolve, animations: nil)
        }
    }
}
#endif
