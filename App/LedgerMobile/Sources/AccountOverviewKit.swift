#if os(iOS)
import SwiftUI
import UIKit

// What stands beside 账户's list on a wide page while no account is chosen:
// the net worth with its trend, and every group with its share of assets.

/// The net worth, what it is made of, and the eye that hides every amount.
struct LedgerUIWorthHead: LedgerUIFormContent {
    var worth: AccountListContent.Worth
    var toggle: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIWorthHead> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let worth = content.worth
            let title = ImportPiece.words(worth.title)
            let icon = LedgerUI.symbol(worth.amountsVisible ? "eye" : "eye.slash", size: 15, weight: .medium, color: .ledgerThemed(.ink))
            let eye = LedgerUIEntryControl()
            icon.translatesAutoresizingMaskIntoConstraints = false
            eye.addSubview(icon)
            eye.accessibilityLabel = worth.amountsVisible ? String(localized: "隐藏金额") : String(localized: "显示金额")
            eye.tap = { [weak self] in self?.content.toggle.run(()) }
            let line = UIView()
            for view in [title, eye] {
                view.translatesAutoresizingMaskIntoConstraints = false
                line.addSubview(view)
            }
            NSLayoutConstraint.activate([
                eye.widthAnchor.constraint(equalToConstant: 44), eye.heightAnchor.constraint(equalToConstant: 44),
                icon.centerXAnchor.constraint(equalTo: eye.centerXAnchor), icon.centerYAnchor.constraint(equalTo: eye.centerYAnchor),
                eye.trailingAnchor.constraint(equalTo: line.trailingAnchor),
                eye.topAnchor.constraint(equalTo: line.topAnchor), eye.bottomAnchor.constraint(equalTo: line.bottomAnchor),
                title.leadingAnchor.constraint(equalTo: line.leadingAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: eye.leadingAnchor),
                title.firstBaselineAnchor.constraint(equalTo: icon.firstBaselineAnchor),
            ])
            let amount = UILabel(), subtotal = ImportPiece.words(worth.subtotal, figures: true)
            amount.attributedText = LedgerUI.total(worth.minorUnits, worth.currency, size: LedgerType.hero, currencyScale: 0.65,
                                                   amountsVisible: worth.amountsVisible)
            amount.accessibilityLabel = worth.amountsVisible
                ? MoneyText.format(minorUnits: worth.minorUnits, currency: worth.currency) : String(localized: "金额已隐藏")
            for (label, scale) in [(amount, 0.5), (subtotal, 0.6)] {
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = scale
            }
            pin(LedgerUI.stack([line, amount, subtotal], spacing: 8), .zero)
        }
    }
}

/// The trend, which Swift Charts draws; it stays the same chart as its points change.
struct LedgerUIWorthTrend: LedgerUIFormContent {
    var trend: AccountListContent.Trend
    /// The charts that have drawn themselves in.
    var reveals: LedgerChartRevealMemory

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.trend == rhs.trend }

    func makeContentView() -> any UIView & UIContentView { TrendView(self) }

    private final class TrendView: LedgerUIFormContentView<LedgerUIWorthTrend> {
        private var chart: (any UIView & UIContentView)?

        override func fill() {
            let configuration = UIHostingConfiguration { [content] in
                AccountsNetWorthChart(points: content.trend.points, currency: content.trend.currency, amountsVisible: content.trend.amountsVisible)
                    .frame(height: 260)
                    .environment(\.ledgerChartRevealMemory, content.reveals)
                    .ledgerAnimation(LedgerMotion.segment, value: content.trend)
            }.margins(.all, 0)
            if let chart {
                chart.configuration = configuration
                return
            }
            let chart = configuration.makeContentView()
            chart.backgroundColor = .clear
            self.chart = chart
            pin(chart, .zero, least: 260)
        }
    }
}

/// How far back the trend looks: equal shares of the line, the chosen one on a capsule.
struct LedgerUIWorthRange: LedgerUIFormContent {
    var chosen: NetWorthTrendRange
    var choose: LedgerUIFormAction<NetWorthTrendRange>

    func makeContentView() -> any UIView & UIContentView { RangeView(self) }

    private final class RangeView: LedgerUIFormContentView<LedgerUIWorthRange> {
        private let row = UIStackView()

        override func build() {
            row.distribution = .fillEqually
            row.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(row)
            let wide = row.widthAnchor.constraint(equalTo: box.widthAnchor)
            wide.priority = .defaultHigh
            NSLayoutConstraint.activate([
                wide, row.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
                row.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor),
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                row.topAnchor.constraint(equalTo: box.topAnchor), row.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            pin(box, .zero)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for range in NetWorthTrendRange.allCases {
                let chosen = range == content.chosen
                let title = ImportPiece.words(range.title, LedgerType.note, .medium, chosen ? .ink : .meta)
                title.textAlignment = .center
                let press = ImportPress()
                let capsule = LedgerUIWell(color: chosen ? .ledgerThemed(.sunken) : .clear, radius: nil)
                LedgerUIPins(title, in: capsule).set(.zero)
                press.hold(capsule)
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
                press.words = [title]
                press.accessibilityLabel = range.title
                press.accessibilityIdentifier = "net-worth-trend-range"
                press.accessibilityTraits = chosen ? [.button, .selected] : .button
                press.tap = { [weak self] in self?.content.choose.run(range) }
                row.addArrangedSubview(press)
            }
        }
    }
}

/// Every group of accounts: how many, what they come to, and their share of assets.
struct LedgerUIAccountGroups: LedgerUIFormContent {
    struct Line: Equatable {
        var id: String
        var title: String
        var count: String
        var amount: String
        var share: String
    }

    var lines: [Line]
    /// Opens the group in the list.
    var open: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { GroupsView(self) }

    private final class GroupsView: LedgerUIFormContentView<LedgerUIAccountGroups> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ImportPiece.words(String(localized: "账户分组"), LedgerType.body, .semibold, .ink, lines: 0)
            title.accessibilityTraits = .header
            let head = LedgerUI.stack([title, LedgerUI.spacer(), ImportPiece.words(String(localized: "占资产"))],
                                      axis: .horizontal, spacing: 8, alignment: .firstBaseline)
            let rule = LedgerUIWell(color: .ledgerThemed(.rule), radius: 0)
            rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            let column = LedgerUI.stack([head, rule] + content.lines.map(line))
            column.setCustomSpacing(10, after: head)
            pin(column, .zero)
        }

        private func line(_ line: Line) -> UIView {
            let title = ImportPiece.words(line.title, LedgerType.body, .regular, .ink)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let count = ImportPiece.words(line.count)
            count.setContentHuggingPriority(.required, for: .horizontal)
            let amount = LedgerUIFitLabel(least: 0.6)
            amount.show(line.amount, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            let share = ImportPiece.words(line.share, figures: true)
            for (label, width) in [(amount as UILabel, 160.0), (share, 64.0)] {
                label.textAlignment = .right
                label.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            let press = ImportPress()
            press.hold(LedgerUI.stack([title, count, amount, share], axis: .horizontal, spacing: 16, alignment: .firstBaseline),
                       NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            press.words = [title, count, amount, share]
            press.accessibilityLabel = LedgerUI.spoken([line.title, line.count, line.amount, line.share])
            press.accessibilityHint = String(localized: "在列表中展开")
            press.tap = { [weak self] in self?.content.open.run(line.id) }
            LedgerUIFormLine.under(press, in: press)
            return press
        }
    }
}
#endif
