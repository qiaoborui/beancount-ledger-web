import SwiftUI

// How far a balance can be trusted: on 账户's list, whether each account is
// 核平, and on an account's own page, the assertion its balance rests on.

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

// MARK: - Account detail

/// Under the balance: the assertion it rests on, and what was booked since.
struct AccountAssertionBreakdown: View {
    let assertions: LedgerAccountAssertions
    let currency: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let covered = assertions.coveredBy {
                line(.balanced(date: covered.date),
                     String(localized: "\(LedgerAssertionDate.short(covered.date)) 的断言已核平本期"))
            } else if let latest = assertions.latest {
                line(latest.holds ? .balanced(date: latest.date) : .failed(difference: nil, currency: nil),
                     latest.holds ? String(localized: "\(LedgerAssertionDate.short(latest.date)) 核平")
                        : String(localized: "\(LedgerAssertionDate.short(latest.date)) 断言"),
                     amount: latest.amount)
                if !latest.holds {
                    line(.failed(difference: nil, currency: nil), String(localized: "账本与断言的差额"),
                         amount: latest.difference, signed: true, color: BalancedPalette.expense)
                }
                if assertions.transactionsSince > 0 {
                    line(.unverified(count: nil), String(localized: "此后 \(assertions.transactionsSince) 笔未核"),
                         amount: assertions.changeSince, signed: true)
                }
            } else {
                line(.neverAsserted, String(localized: "从未断言，还不能确认这个余额"))
            }
        }
    }

    private func line(_ standing: LedgerAssertionStanding, _ text: String, amount: Int? = nil, signed: Bool = false,
                      color: Color = BalancedPalette.ink) -> some View {
        HStack(spacing: 6) {
            Image(systemName: standing.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(standing.color)
                .accessibilityHidden(true)
            Text(text)
                .balancedFont(size: LedgerType.body, weight: .text)
                .monospacedDigit()
                .foregroundStyle(standing.color)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let amount {
                AmountLabel(minorUnits: signed ? abs(amount) : amount, currency: currency,
                            prefix: signed ? (amount > 0 ? "+" : amount < 0 ? "−" : "") : "",
                            font: BalancedWeight.text.font(size: LedgerType.body, relativeTo: .body), color: color)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An assertion in the account's history, at the point it vouches for:
/// everything below it. The latest one stands out; older ones are a quiet line.
struct AccountAssertionRow: View {
    let assertion: LedgerCheckedAssertion
    let currency: String
    let isLatest: Bool
    /// Transactions listed above the latest assertion.
    let transactionsSince: Int

    private var tint: Color { assertion.holds ? BalancedPalette.income : BalancedPalette.expense }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: assertion.holds ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: isLatest ? 18 : 14, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(LedgerAssertionDate.short(assertion.date)) 余额断言")
                    .balancedFont(size: isLatest ? LedgerType.body : LedgerType.note, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(tint)
                if !assertion.holds {
                    HStack(spacing: 3) {
                        Text("账本是")
                            .balancedFont(size: LedgerType.note)
                        AmountLabel(minorUnits: assertion.computedBalance, currency: currency,
                                    font: BalancedWeight.text.font(size: LedgerType.note, relativeTo: .caption),
                                    color: BalancedPalette.secondary)
                        Text("，差额在这之前")
                            .balancedFont(size: LedgerType.note)
                    }
                    .foregroundStyle(BalancedPalette.secondary)
                    .lineLimit(1)
                } else if isLatest {
                    Text(transactionsSince > 0 ? String(localized: "以上 \(transactionsSince) 笔未核，以下已核平") : String(localized: "以下已核平"))
                        .balancedFont(size: LedgerType.note)
                        .monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AmountLabel(minorUnits: assertion.amount, currency: currency,
                        font: BalancedWeight.medium.font(size: isLatest ? LedgerType.body : LedgerType.note, relativeTo: .body), color: tint)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.horizontal, isLatest || !assertion.holds ? 14 : 0)
        .frame(minHeight: isLatest ? 56 : 36)
        .background {
            if isLatest || !assertion.holds {
                RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous).fill(tint.opacity(0.1))
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account-assertion-" + assertion.date)
    }
}
