#if os(iOS)
import LinkPresentation
import SwiftUI
import UIKit

// The sheets that share transactions or an event, in UIKit: the receipt, the
// statement and the event's settlement, which are also the pictures sent,
// and the buttons under them.

/// A picture to share, as large as it will be sent.
struct LedgerUIShareCard: LedgerUIFormContent {
    enum Kind: Equatable {
        case receipt(LedgerTransaction, labels: [String: String])
        case statement([LedgerTransaction], labels: [String: String])
        /// `ratio` is how much larger the text is than it was drawn for.
        case event(EventTagReport, width: CGFloat, ratio: CGFloat, amountsVisible: Bool)
    }

    var kind: Kind
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    /// The picture, always in light colours unless told otherwise.
    @MainActor
    static func picture(_ kind: Kind, scale: CGFloat, style: UIUserInterfaceStyle = .light) -> UIImage {
        let board = LedgerUIShareBoard(kind)
        let holder = UIView(frame: board.bounds)
        // An event's card has round corners, and the picture none.
        if case .event = kind { holder.backgroundColor = .systemBackground }
        holder.addSubview(board)
        holder.settle(scale: scale, style: style)
        holder.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: holder.bounds.size, format: format).image { holder.layer.render(in: $0.cgContext) }
    }

    private final class CardView: LedgerUIFormContentView<LedgerUIShareCard> {
        private var board: LedgerUIShareBoard?

        override func fill() {
            board?.removeFromSuperview()
            let next = LedgerUIShareBoard(content.kind)
            next.translatesAutoresizingMaskIntoConstraints = false
            addSubview(next)
            NSLayoutConstraint.activate([
                next.widthAnchor.constraint(equalToConstant: next.bounds.width),
                next.heightAnchor.constraint(equalToConstant: next.bounds.height),
                next.centerXAnchor.constraint(equalTo: centerXAnchor),
                next.topAnchor.constraint(equalTo: topAnchor, constant: content.top),
                bottomAnchor.constraint(equalTo: next.bottomAnchor, constant: content.bottom),
            ])
            board = next
        }
    }
}

private extension UIView {
    /// Draws at the picture's scale and in its colours, not the screen's: a
    /// view in no window is not told of them.
    func settle(scale: CGFloat, style: UIUserInterfaceStyle) {
        let traits = UITraitCollection(userInterfaceStyle: style)
        overrideUserInterfaceStyle = style
        contentScaleFactor = scale
        backgroundColor = backgroundColor?.resolvedColor(with: traits)
        if let label = self as? UILabel, let words = label.attributedText {
            let settled = NSMutableAttributedString(attributedString: words)
            words.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: words.length)) { color, range, _ in
                guard let color = color as? UIColor else { return }
                settled.addAttribute(.foregroundColor, value: color.resolvedColor(with: traits), range: range)
            }
            label.attributedText = settled
        }
        (self as? LedgerUIShareDrawing)?.settled = traits
        for view in subviews { view.settle(scale: scale, style: style) }
    }
}

/// The card itself, with its frame set.
@MainActor
final class LedgerUIShareBoard: UIView {
    init(_ kind: LedgerUIShareCard.Kind) {
        let piece: LedgerUISharePiece
        let width: CGFloat
        switch kind {
        case let .receipt(transaction, labels):
            piece = LedgerUIShareReceipt(transaction: transaction, labels: labels).piece
            width = 340
        case let .statement(transactions, labels):
            piece = LedgerUIShareStatement(transactions: transactions, labels: labels).piece
            width = 360
        case let .event(report, room, ratio, visible):
            piece = LedgerUIShareSettlement(report: report, ratio: ratio, visible: visible).piece
            width = max(1, room)
        }
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: piece.size(width).height))
        let paper = UIView(frame: bounds)
        addSubview(paper)
        if case .event = kind {
            paper.layer.cornerRadius = LedgerRadius.sm
            paper.layer.cornerCurve = .continuous
            paper.clipsToBounds = true
            addSubview(LedgerUIShareDrawing.outline(bounds, radius: LedgerRadius.sm, color: .ledgerThemed(.edge)))
        } else {
            paper.backgroundColor = .ledgerThemed(.page)
        }
        piece.place(paper.bounds, paper)
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - One transaction

@MainActor
private struct LedgerUIShareReceipt {
    let transaction: LedgerTransaction
    let labels: [String: String]

    var piece: LedgerUISharePiece {
        let shown = TransactionPresentation(transaction: transaction)
        let category = TransactionVisualCategory.resolve(transaction: transaction, presentation: shown, accountLabels: labels)
        let badge: String = if shown.isRefund {
            String(localized: "退款")
        } else {
            switch shown.kind {
            case .expense: String(localized: "支出")
            case .income: String(localized: "收入")
            case .transfer: String(localized: "转账")
            }
        }
        let head = LedgerUISharePiece.row([
            .note("LEDGER", .semibold, .ink, tracking: 1.5),
            .note(String(localized: "· 记账凭证")),
            .space,
            .tag(badge, color: .ledgerThemed(shown.kind.shareToken(neutral: .meta))),
        ], spacing: 8)

        var hero: [LedgerUISharePiece] = [
            .text(amountPrefix(shown.kind) + MoneyText.format(minorUnits: abs(shown.minorUnits), currency: shown.currency),
                  font: LedgerUI.font(LedgerType.hero, .medium).ledgerMonospacedDigits,
                  color: .ledgerThemed(shown.kind.shareToken(neutral: .ink)), lines: 1, centered: true, least: 0.7),
            .text(shown.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), centered: true),
        ]
        if !shown.subtitle.isEmpty {
            hero.append(.text(shown.subtitle, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), centered: true))
        }

        var facts: [LedgerUISharePiece] = [
            fact(String(localized: "交易时间"), TransactionDateHeaderFormatter.format(transaction.date)),
            fact(String(localized: "消费分类"), category.categoryLabel),
        ]
        for posting in transaction.postings.prefix(4) {
            let amount = MoneyText.format(minorUnits: abs(posting.amount), currency: posting.currency ?? shown.currency)
            facts.append(fact(labels[posting.account] ?? posting.account, (posting.amount >= 0 ? "+" : "−") + amount))
        }
        if let tags = transaction.tags, !tags.isEmpty {
            facts.append(.row([.note(String(localized: "交易标签")), .space, .row(tags.map { .note("#\($0)", .regular, .ink) }, spacing: 8)]))
        }

        let flow = TransactionMoneyFlow.build(transaction: transaction, accountLabels: labels, defaultCurrency: shown.currency)
        var parts: [LedgerUISharePiece] = [
            head,
            .column(hero, spacing: 6).padded(UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)),
            .rule(),
        ]
        if !flow.fromLegs.isEmpty || !flow.toLegs.isEmpty { parts.append(money(flow)) }
        parts += [
            .rule(),
            .column(facts, spacing: 9),
            .rule(),
            .row([
                .verified(String(localized: "复式平衡 · 双向校验"), weight: .semibold),
                .space,
                .tiny(String(localized: "由 Beancount 生成")),
            ]),
        ]
        return LedgerUISharePiece.column(parts, spacing: 16).padded(20)
    }

    private func fact(_ title: String, _ value: String) -> LedgerUISharePiece {
        .row([.note(title), .space, .note(value, .medium, .ink)])
    }

    private func money(_ flow: TransactionMoneyFlow) -> LedgerUISharePiece {
        LedgerUISharePiece.column([
            .note(String(localized: "资金流向"), .medium),
            .row([
                side(String(localized: "来源"), flow.fromLegs),
                LedgerUISharePiece.symbol("arrow.right", size: 11, weight: .semibold, color: .ledgerThemed(.edge))
                    .padded(UIEdgeInsets(top: 38, left: 0, bottom: 0, right: 0)),
                side(String(localized: "去向"), flow.toLegs),
            ], spacing: 12, top: true),
        ], spacing: 10, edge: .leading)
    }

    private func side(_ title: String, _ legs: [TransactionMoneyFlowLeg]) -> LedgerUISharePiece {
        var parts: [LedgerUISharePiece] = [.note(title)]
        for leg in legs {
            let amount = MoneyText.format(minorUnits: abs(leg.amount), currency: leg.currency)
            parts.append(LedgerUISharePiece.column([
                LedgerUISharePiece.symbol(outlineGlyph(leg.iconName), size: 15, color: .ledgerThemed(.ink))
                    .ringed(28, color: .ledgerThemed(.edge)),
                .text(leg.label, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1, cut: .byTruncatingMiddle),
                .text(leg.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: 1, cut: .byTruncatingMiddle),
                .text(amount, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink), lines: 1, least: 0.8),
            ], spacing: 4, edge: .leading).wide.spoken(LedgerUI.spoken([leg.label, leg.account, amount])))
        }
        if legs.isEmpty { parts.append(.note(String(localized: "无对应分录"))) }
        return LedgerUISharePiece.column(parts, spacing: 10, edge: .leading).wide
    }
}

// MARK: - Several transactions

@MainActor
private struct LedgerUIShareStatement {
    /// No more of them fit a picture that can still be read.
    private static let most = 45

    let transactions: [LedgerTransaction]
    let labels: [String: String]

    var piece: LedgerUISharePiece {
        let sorted = transactions.sorted { $0.date > $1.date }
        var days: [LedgerUISharePiece] = []
        let grouped = Dictionary(grouping: sorted.prefix(Self.most), by: \.date)
        for date in grouped.keys.sorted(by: >) { days.append(day(date, grouped[date] ?? [])) }
        if sorted.count > Self.most {
            days.append(LedgerUISharePiece.tiny(String(localized: "... 仅展示前 45 笔，共 \(sorted.count) 笔流水"))
                .padded(UIEdgeInsets(top: 2, left: 0, bottom: 0, right: 0)))
        }
        return LedgerUISharePiece.column([
            .column([
                .row([
                    .row([
                        .note("LEDGER", .semibold, .ink, tracking: 1.8),
                        .note("·"),
                        .note(String(localized: "流水对账明细"), .medium, .ink),
                    ], spacing: 6),
                    .space,
                    .tiny(String(localized: "共 \(sorted.count) 笔")),
                ]),
                .row([.note(span(sorted)), .space], spacing: 5),
            ], spacing: 10),
            .rule(),
            .column(days, spacing: 14),
            .rule(),
            .row([
                .verified(String(localized: "复式平衡凭证 · 真实流水记录"), weight: .bold),
                .space,
                .text("BeanPilot", font: LedgerUI.mono(LedgerType.tiny), color: .ledgerThemed(.meta)),
            ]),
        ], spacing: 16).padded(20)
    }

    private func span(_ sorted: [LedgerTransaction]) -> String {
        guard let first = sorted.last?.date, let last = sorted.first?.date else { return String(localized: "流水清单") }
        if first == last { return TransactionDateHeaderFormatter.format(first) }
        return first.replacingOccurrences(of: "-", with: ".") + " — " + last.replacingOccurrences(of: "-", with: ".")
    }

    private func day(_ date: String, _ transactions: [LedgerTransaction]) -> LedgerUISharePiece {
        var rows: [LedgerUISharePiece] = []
        for (index, transaction) in transactions.enumerated() {
            if index > 0 { rows.append(.rule()) }
            rows.append(row(transaction).padded(UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)))
        }
        return LedgerUISharePiece.column([
            LedgerUISharePiece.row([
                .note(TransactionDateHeaderFormatter.format(date), .medium, .ink),
                .space,
                .tiny(String(localized: "\(transactions.count) 笔")),
            ], spacing: 6).padded(UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)),
            .column(rows),
        ], spacing: 8, edge: .leading)
    }

    private func row(_ transaction: LedgerTransaction) -> LedgerUISharePiece {
        let shown = TransactionPresentation(transaction: transaction)
        let category = TransactionVisualCategory.resolve(transaction: transaction, presentation: shown, accountLabels: labels).categoryLabel
        let title = [transaction.payee, transaction.narration, category].first { !$0.isEmpty } ?? ""
        let detail = transaction.payee.isEmpty || transaction.narration.isEmpty ? category : "\(category) · \(transaction.narration)"
        var under: [LedgerUISharePiece] = [
            .text(detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1),
        ]
        if let tag = transaction.tags?.first, !tag.isEmpty { under.append(.tiny("#\(tag)", .ink)) }
        var end: [LedgerUISharePiece] = [
            .text(amountPrefix(shown.kind) + MoneyText.format(minorUnits: abs(shown.minorUnits), currency: shown.currency),
                  font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                  color: .ledgerThemed(shown.kind.shareToken(neutral: .ink)), lines: 1),
        ]
        if let account = funding(transaction), !account.isEmpty {
            end.append(.text(account, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta), lines: 1, trailing: true))
        }
        return .row([
            .column([
                .text(title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1),
                .row(under, spacing: 6),
            ], spacing: 2.5, edge: .leading),
            .space,
            .column(end, spacing: 2, edge: .trailing),
        ], spacing: 12)
    }

    private func funding(_ transaction: LedgerTransaction) -> String? {
        guard let account = transaction.postings.first(where: {
            $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:")
        })?.account else { return nil }
        if let label = labels[account], !label.isEmpty { return label }
        return account.components(separatedBy: ":").last ?? account
    }
}

// MARK: - An event

@MainActor
private struct LedgerUIShareSettlement {
    let report: EventTagReport
    let ratio: CGFloat
    let visible: Bool

    private static let line = LedgerUISharePiece.rule(.separator, height: 0.8)

    var piece: LedgerUISharePiece {
        let ground = UIColor.secondarySystemGroupedBackground
        var head: [LedgerUISharePiece] = [
            .row([
                .row([
                    .symbol("tag.fill", size: 14, color: .ledgerThemed(.ink)),
                    words("#" + report.tag, size: LedgerType.body, .semibold, .ink),
                ], spacing: 6),
                .space,
                words(String(localized: "事件财务结算单"), .medium),
            ]),
            LedgerUISharePiece.column([
                words(String(localized: "结算总支出")),
                amount(report.netSpend, report.currency, size: LedgerType.hero, token: .expense),
            ], spacing: 4).padded(UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)),
        ]
        if let start = report.startDate, let end = report.endDate {
            let average = MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency)
            head.append(figure(start == end ? start : String(localized: "\(start) 至 \(end) · 共 \(report.daysCount) 天 · 日均 \(average)"),
                               .regular, .secondary))
        }
        var parts: [LedgerUISharePiece] = [LedgerUISharePiece.column(head, spacing: 12).padded(18, ground: ground), Self.line]

        if !report.categoryBreakdown.isEmpty {
            var rows = [words(String(localized: "分类构成"), .semibold)]
            for category in report.categoryBreakdown.prefix(5) {
                rows.append(.row([
                    words(category.label, .medium, .ink),
                    .space,
                    figure(String(format: "%.1f%%", category.percentage * 100), .semibold, .secondary),
                    figure(MoneyText.format(minorUnits: category.amount, currency: report.currency), .semibold, .ink),
                ]))
            }
            parts += [LedgerUISharePiece.column(rows, spacing: 10, edge: .leading).padded(18, ground: ground), Self.line]
        }

        var rows: [LedgerUISharePiece] = [
            .row([
                words(String(localized: "精选流水"), .semibold),
                .space,
                words(String(localized: "共 \(report.transactions.count) 笔")),
            ]),
        ]
        for transaction in report.transactions.prefix(6) {
            let shown = TransactionPresentation(transaction: transaction)
            rows.append(.row([
                .column([
                    words(shown.title, .medium, .ink, lines: 1),
                    words(transaction.date),
                ], spacing: 2, edge: .leading),
                .space,
                amount(shown.minorUnits, shown.currency, prefix: amountPrefix(shown.kind), size: LedgerType.note,
                       token: shown.kind == .income ? .income : .ink),
            ]))
        }
        parts.append(LedgerUISharePiece.column(rows, spacing: 10, edge: .leading).padded(18, ground: ground))

        let foot = LedgerUISharePiece.row([
            .row([
                .symbol("waveform.path.ecg", size: 10, color: .ledgerThemed(.secondary)),
                words("Beancount Ledger Web", .medium),
            ], spacing: 4),
            .space,
            words(Date().formatted(.dateTime.year().month().day())),
        ]).padded(UIEdgeInsets(top: 10, left: 18, bottom: 10, right: 18))
        parts.append(LedgerUISharePiece.column([Self.line, foot], spacing: 4).padded(0, ground: ground))
        return .column(parts)
    }

    /// Words that grow with the text's size.
    private func words(_ text: String, size: CGFloat = LedgerType.note, _ weight: UIFont.Weight = .regular,
                       _ token: LedgerThemeToken = .secondary, lines: Int = 0) -> LedgerUISharePiece {
        .text(text, font: .systemFont(ofSize: (size * ratio).rounded(.toNearestOrEven), weight: weight), color: .ledgerThemed(token), lines: lines)
    }

    /// Figures, at one size.
    private func figure(_ text: String, _ weight: UIFont.Weight, _ token: LedgerThemeToken) -> LedgerUISharePiece {
        .text(text, font: .systemFont(ofSize: LedgerType.note, weight: weight).ledgerMonospacedDigits, color: .ledgerThemed(token))
    }

    /// `AmountLabel`: shortened where it does not fit.
    private func amount(_ minorUnits: Int, _ currency: String, prefix: String = "", size: CGFloat, token: LedgerThemeToken) -> LedgerUISharePiece {
        let font = UIFont.systemFont(ofSize: size, weight: .semibold).ledgerMonospacedDigits
        func piece(_ text: String) -> LedgerUISharePiece {
            .text((prefix + text).replacingOccurrences(of: "-", with: "−"), font: font, color: .ledgerThemed(token), lines: 1, least: 0.65)
        }
        guard visible else { return piece("••••••").spoken(prefix + String(localized: "金额已隐藏")) }
        let full = piece(MoneyText.format(minorUnits: minorUnits, currency: currency))
        let short = piece(MoneyText.formatCompact(minorUnits: minorUnits, currency: currency))
        let wish = full.size(nil).width
        return LedgerUISharePiece(size: { width in
            guard let width, width < wish else { return full.size(nil) }
            return short.size(width)
        }, place: { frame, board in
            (frame.width < wish ? short : full).place(frame, board)
        }).spoken(prefix + MoneyText.format(minorUnits: minorUnits, currency: currency))
    }
}

// MARK: - Shared pieces

private extension TransactionKind {
    func shareToken(neutral: LedgerThemeToken) -> LedgerThemeToken {
        switch self {
        case .expense: .expense
        case .income: .income
        case .transfer: neutral
        }
    }
}

private extension LedgerUISharePiece {
    static func note(_ text: String, _ weight: UIFont.Weight = .regular, _ token: LedgerThemeToken = .meta, tracking: CGFloat = 0) -> LedgerUISharePiece {
        .text(text, font: LedgerUI.font(LedgerType.note, weight), color: .ledgerThemed(token), tracking: tracking)
    }

    static func tiny(_ text: String, _ token: LedgerThemeToken = .meta) -> LedgerUISharePiece {
        .text(text, font: LedgerUI.font(LedgerType.tiny).ledgerMonospacedDigits, color: .ledgerThemed(token))
    }

    /// `BalancedTag`.
    static func tag(_ text: String, color: UIColor) -> LedgerUISharePiece {
        LedgerUISharePiece.text(text, font: LedgerUI.font(LedgerType.note, .medium), color: color)
            .padded(UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8), ground: color.withAlphaComponent(0.12), capsule: true)
    }

    static func verified(_ text: String, weight: UIImage.SymbolWeight) -> LedgerUISharePiece {
        .row([.symbol("checkmark", size: 10, weight: weight, color: .ledgerThemed(.income)), .tiny(text, .income)], spacing: 4)
    }
}

// MARK: - The share sheet

/// 票据长图 and 文字清单: two marks over a hairline.
struct LedgerUIShareTabs: LedgerUIFormContent {
    var titles: [String]
    var chosen: Int
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { TabsView(self) }

    private final class TabsView: LedgerUIFormContentView<LedgerUIShareTabs> {
        private var tabs: [(control: UIControl, mark: LedgerUIWell, title: UILabel)] = []

        override func build() {
            tabs = content.titles.indices.map { index in
                let control = UIControl()
                let mark = LedgerUIWell(radius: nil)
                let title = UILabel()
                mark.isUserInteractionEnabled = false
                for (view, box) in [(title, mark), (mark, control)] as [(UIView, UIView)] {
                    view.translatesAutoresizingMaskIntoConstraints = false
                    box.addSubview(view)
                    NSLayoutConstraint.activate([
                        view.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                        view.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                        view.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                        view.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor),
                    ])
                }
                let snug = title.leadingAnchor.constraint(equalTo: mark.leadingAnchor, constant: 13)
                snug.priority = .init(999)
                let low = mark.heightAnchor.constraint(equalToConstant: 32)
                low.priority = .defaultLow
                NSLayoutConstraint.activate([
                    snug, low,
                    mark.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                    control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                ])
                control.isAccessibilityElement = true
                control.addAction(UIAction { [weak self] _ in self?.content.choose.run(index) }, for: .touchUpInside)
                return (control, mark, title)
            }
            let row = LedgerUI.stack(tabs.map(\.control), axis: .horizontal)
            row.distribution = .fillEqually
            pin(row, NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), least: 44)
            LedgerUIFormLine.under(row, in: self)
        }

        override func fill() {
            for (index, tab) in tabs.enumerated() {
                let chosen = index == content.chosen
                tab.title.numberOfLines = 1
                LedgerUI.set(tab.title, content.titles[index], font: LedgerUI.font(LedgerType.body, .medium),
                             color: .ledgerThemed(chosen ? .onMark : .secondary))
                tab.mark.backgroundColor = .ledgerThemed(chosen ? .mark : .sunken)
                tab.control.accessibilityLabel = content.titles[index]
                tab.control.accessibilityTraits = chosen ? [.button, .selected] : .button
            }
        }
    }
}

/// The list in words, in a well, which can be selected.
struct LedgerUIShareText: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { TextView(self) }

    private final class TextView: LedgerUIFormContentView<LedgerUIShareText> {
        private let words = LedgerAgentRowText()

        override func build() {
            let well = LedgerUIWell(radius: LedgerRound.card)
            words.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(words)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 16),
                words.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -16),
                words.topAnchor.constraint(equalTo: well.topAnchor, constant: 14),
                words.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -14),
            ])
            pin(well, NSDirectionalEdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20))
        }

        override func fill() {
            words.attributedText = NSAttributedString(string: content.text, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink),
            ])
            words.accessibilityLabel = content.text
            words.accessibilityValue = ""
            words.accessibilityTraits = .staticText
        }
    }
}

/// Two buttons side by side at the sheet's foot: copy, and send.
struct LedgerUIShareBar: LedgerUIFormContent {
    var copyTitle: String
    var sendTitle: String
    /// The picture is still being made.
    var busy = false
    var copy: LedgerUIFormAction<Void>
    /// Given the button, for the sheet that opens beside it.
    var send: LedgerUIFormAction<UIView>

    func makeContentView() -> any UIView & UIContentView { BarView(self) }

    private final class BarView: LedgerUIFormContentView<LedgerUIShareBar> {
        private let copy = LedgerUIEntryControl()
        private let send = LedgerUIShareControl(shrinks: true)
        private let copyTitle = UILabel()
        private let sendTitle = UILabel()
        private let ground = LedgerUIWell(color: .ledgerThemed(.fill), radius: 3)
        private let wheel = UIActivityIndicatorView(style: .medium)

        override func build() {
            wheel.color = .ledgerThemed(.onFill)
            for title in [copyTitle, sendTitle] { title.numberOfLines = 0 }
            copy.hold(LedgerUIWell(radius: nil))
            copy.hold(copyTitle, NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18), centered: true)
            send.hold(ground)
            let words = LedgerUI.stack([wheel, sendTitle], axis: .horizontal, spacing: 6, alignment: .center)
            words.isUserInteractionEnabled = false
            words.translatesAutoresizingMaskIntoConstraints = false
            send.addSubview(words)
            NSLayoutConstraint.activate([
                words.centerXAnchor.constraint(equalTo: send.centerXAnchor),
                words.centerYAnchor.constraint(equalTo: send.centerYAnchor),
                words.leadingAnchor.constraint(greaterThanOrEqualTo: send.leadingAnchor),
                words.topAnchor.constraint(greaterThanOrEqualTo: send.topAnchor),
                copy.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
                send.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])
            copy.tap = { [weak self] in self?.content.copy.run(()) }
            send.tap = { [weak self] in
                guard let self else { return }
                content.send.run(send)
            }
            let row = LedgerUI.stack([copy, send], axis: .horizontal, spacing: 10, alignment: .center)
            row.distribution = .fillEqually
            pin(row, NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20), least: 48)
            let rule = LedgerUIRule()
            rule.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rule)
            NSLayoutConstraint.activate([
                rule.topAnchor.constraint(equalTo: topAnchor),
                rule.leadingAnchor.constraint(equalTo: leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }

        override func fill() {
            let font = LedgerUI.font(LedgerType.body, .medium)
            let sendWords = content.busy ? String(localized: "生成图片中...") : content.sendTitle
            LedgerUI.set(copyTitle, content.copyTitle, font: font, color: .ledgerThemed(.ink))
            LedgerUI.set(sendTitle, sendWords, font: font, color: .ledgerThemed(.onFill))
            for title in [copyTitle, sendTitle] { title.textAlignment = .center }
            copy.accessibilityLabel = content.copyTitle
            send.accessibilityLabel = sendWords
            send.isEnabled = !content.busy
            send.accessibilityTraits = content.busy ? [.button, .notEnabled] : .button
            ground.alpha = content.busy ? 0.6 : 1
            if content.busy { wheel.startAnimating() } else { wheel.stopAnimating() }
        }
    }
}

/// Shrinks under the finger, which feels it (`PressScaleButtonStyle`).
@MainActor
final class LedgerUIShareControl: LedgerUIEntryControl {
    override var isHighlighted: Bool {
        didSet { if isHighlighted, !oldValue, !UIAccessibility.isReduceMotionEnabled { LedgerFeedback.light() } }
    }
}

/// A button across an event's share sheet, at one text size.
struct LedgerUIShareButton: LedgerUIFormContent {
    var title: String
    var symbol: String
    var primary: Bool
    var tap: LedgerUIFormAction<UIView>

    func makeContentView() -> any UIView & UIContentView { ButtonView(self) }

    private final class ButtonView: LedgerUIFormContentView<LedgerUIShareButton> {
        private let control = LedgerUIShareControl(shrinks: true)
        private let image = UIImageView()
        private let title = UILabel()
        private let ground = LedgerUIWell(radius: LedgerRadius.sm)
        private var height: NSLayoutConstraint?

        override func build() {
            image.contentMode = .center
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.setContentCompressionResistancePriority(.required, for: .horizontal)
            title.numberOfLines = 0
            control.hold(ground)
            let line = LedgerUI.stack([image, title], axis: .horizontal, spacing: 6, alignment: .center)
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            control.addSubview(line)
            let height = control.heightAnchor.constraint(equalToConstant: 46)
            self.height = height
            NSLayoutConstraint.activate([
                height,
                line.centerXAnchor.constraint(equalTo: control.centerXAnchor),
                line.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                line.leadingAnchor.constraint(greaterThanOrEqualTo: control.leadingAnchor),
            ])
            control.tap = { [weak self] in
                guard let self else { return }
                content.tap.run(control)
            }
            pin(control, .zero)
        }

        override func fill() {
            let weight: UIFont.Weight = content.primary ? .semibold : .medium
            let color = UIColor.ledgerThemed(content.primary ? .onFill : .ink)
            height?.constant = content.primary ? 46 : 44
            ground.backgroundColor = content.primary ? .ledgerThemed(.fill) : .tertiarySystemFill
            image.image = LedgerAgentRowType.symbol(content.symbol, size: LedgerType.body, weight: content.primary ? .semibold : .medium)
            image.tintColor = color
            LedgerUI.set(title, content.title, font: .systemFont(ofSize: LedgerType.body, weight: weight), color: color)
            control.accessibilityLabel = content.title
        }
    }
}

// MARK: - The file sheets

/// A line of a sheet that hands over a file, in the system's body text: words
/// after a symbol, and a button where it has something to do.
struct LedgerUIShareLine: LedgerUIFormContent {
    /// Where the words beside a symbol start.
    static let text: CGFloat = 55 + 2 / 3
    var id: String?
    var text: String
    var symbol: String?
    var secondary = false
    var enabled = true
    var tap: LedgerUIFormAction<UIView>?

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIFormContentView<LedgerUIShareLine> {
        private let control = LedgerUIEntryControl()
        private let image = UIImageView()
        private let label = UILabel()

        override func build() {
            image.contentMode = .center
            image.widthAnchor.constraint(equalToConstant: 24).isActive = true
            image.tintColor = .ledgerThemed(.fill)
            label.numberOfLines = 0
            control.hold(LedgerUI.stack([image, label], axis: .horizontal, spacing: LedgerUIShareLine.text - 40, alignment: .center), centered: true)
            control.tap = { [weak self] in
                guard let self else { return }
                content.tap?.run(control)
            }
            pin(control, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 22 + 1 / 3)
        }

        override func fill() {
            let acts = content.tap != nil
            image.isHidden = content.symbol == nil
            image.image = content.symbol.flatMap {
                UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .large))
            }
            LedgerUI.set(label, content.text, font: .preferredFont(forTextStyle: .body),
                         color: acts ? .ledgerThemed(.fill) : content.secondary ? .secondaryLabel : .label)
            control.isUserInteractionEnabled = acts
            control.isEnabled = content.enabled
            label.alpha = content.enabled ? 1 : 0.4
            image.alpha = label.alpha
            control.accessibilityIdentifier = content.id
            control.accessibilityLabel = content.text
            control.accessibilityTraits = acts ? content.enabled ? .button : [.button, .notEnabled] : .staticText
        }
    }
}

/// An event's whole file, in the middle of its sheet.
struct LedgerUIShareFile: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    var button: String
    var tap: LedgerUIFormAction<UIView>

    func makeContentView() -> any UIView & UIContentView { FileView(self) }

    private final class FileView: LedgerUIFormContentView<LedgerUIShareFile> {
        private let title = UILabel()
        private let detail = UILabel()
        private let control = LedgerUIEntryControl()
        private let image = UIImageView()
        private let words = UILabel()

        override func build() {
            for label in [title, detail, words] { label.numberOfLines = 0 }
            image.tintColor = .ledgerThemed(.fill)
            image.contentMode = .center
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.setContentCompressionResistancePriority(.required, for: .horizontal)
            control.hold(LedgerUI.stack([image, words], axis: .horizontal, spacing: 8, alignment: .center))
            control.accessibilityIdentifier = content.id
            control.tap = { [weak self] in
                guard let self else { return }
                content.tap.run(control)
            }
            let stack = LedgerUI.stack([title, detail, control], spacing: 16, alignment: .center)
            stack.setCustomSpacing(18, after: detail)
            pin(stack, .zero)
        }

        override func fill() {
            let body = UIFont.preferredFont(forTextStyle: .body)
            LedgerUI.set(title, content.title, font: .preferredFont(forTextStyle: .headline), color: .label)
            LedgerUI.set(detail, content.detail, font: body, color: .label)
            LedgerUI.set(words, content.button, font: body, color: .ledgerThemed(.fill))
            image.image = UIImage(systemName: "square.and.arrow.up", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
            control.accessibilityLabel = content.button
        }
    }
}

/// A picture's file as the share sheet names it.
final class LedgerUIShareItem: NSObject, UIActivityItemSource {
    private let url: URL
    private let title: String

    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { url }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        if let icon = UIImage(systemName: "doc.text.image") { metadata.iconProvider = NSItemProvider(object: icon) }
        return metadata
    }
}
#endif
