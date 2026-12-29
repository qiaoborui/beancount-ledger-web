import SwiftUI

// How far a balance can be trusted: on 账户's list, whether each account is
// 核平. An account's own page says which assertion its balance rests on
// (`AccountDetailController`).

extension LedgerAssertionStanding {
    var symbol: String {
        switch self {
        case .failed: "exclamationmark.circle.fill"
        case .balanced: "checkmark.circle.fill"
        case .unverified, .neverAsserted: "circle.dashed"
        }
    }

    var token: LedgerThemeToken {
        switch self {
        case .failed: .expense
        case .balanced: .income
        case .unverified, .neverAsserted: .secondary
        }
    }

    var color: Color { Color(uiColor: .ledgerThemed(token)) }

    func text(currency: String, amountsVisible: Bool) -> String {
        switch self {
        case let .failed(difference, assertedCurrency):
            guard amountsVisible, let difference else { return String(localized: "与断言不符") }
            let amount = MoneyText.format(minorUnits: abs(difference), currency: assertedCurrency ?? currency)
            return String(localized: "与断言差 \(amount)")
        case let .balanced(date):
            guard let date else { return String(localized: "已核平") }
            return String(localized: "\(LedgerAssertionDate.short(date)) 核平")
        case let .unverified(count):
            guard let count else { return String(localized: "待对账") }
            return String(localized: "\(count) 笔未核")
        case .neverAsserted:
            return String(localized: "从未断言")
        }
    }
}

enum LedgerAssertionDate {
    /// "12/01", with the year when it is not this one.
    static func short(_ date: String, now: Date = Date()) -> String {
        let parts = date.split(separator: "-")
        guard parts.count == 3 else { return date }
        let thisYear = String(LedgerDateRange.calendar.component(.year, from: now))
        return parts[0] == thisYear ? "\(parts[1])/\(parts[2])" : "\(parts[0])/\(parts[1])/\(parts[2])"
    }
}

/// An account's standing as a symbol and a few words.
struct AccountStandingLabel: View {
    let standing: LedgerAssertionStanding
    let currency: String
    let amountsVisible: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: standing.symbol)
                .font(.system(size: 11, weight: .medium))
                .accessibilityHidden(true)
            Text(standing.text(currency: currency, amountsVisible: amountsVisible))
                .balancedFont(size: LedgerType.note)
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(standing.color)
    }
}
