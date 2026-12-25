import Foundation

/// What 问 Pilot on a page is about. The question Pilot gets is what the
/// person typed, then the transaction, account or bill entry on the page, so
/// nobody has to describe it.
enum LedgerPilotSubject: Equatable, Sendable {
    case transaction(LedgerTransaction)
    case account(account: String, label: String, currency: String)
    /// An entry of a bill being reviewed, not in the ledger yet.
    case importEntry(LedgerImportEntry)

    var systemImage: String {
        switch self {
        case .transaction: "list.bullet.rectangle"
        case .account: "building.columns"
        case .importEntry: "square.and.arrow.down"
        }
    }

    var title: String {
        switch self {
        case let .transaction(transaction):
            [transaction.payee, transaction.narration].first { !$0.isEmpty } ?? String(localized: "这笔交易")
        case let .account(account, label, _): label.isEmpty ? account : label
        case let .importEntry(entry): entry.payee.isEmpty ? String(localized: "这笔账单") : entry.payee
        }
    }

    var caption: String {
        switch self {
        case .transaction: String(localized: "Pilot 会带着这笔交易回答。")
        case .account: String(localized: "Pilot 会带着这个账户回答。")
        case .importEntry: String(localized: "会先保存核对进度，之后可以从导入页继续。")
        }
    }

    var examples: [(icon: String, text: String)] {
        switch self {
        case .transaction:
            [("tag", String(localized: "这笔的分类对吗？")),
             ("chart.bar", String(localized: "我在这家一共花了多少？")),
             ("square.on.square", String(localized: "这笔是不是记重了？"))]
        case let .account(account, _, _):
            if account.hasPrefix("Expenses:") || account.hasPrefix("Income:") {
                [("chart.bar", String(localized: "最近几个月变化大吗？")),
                 ("arrow.up.arrow.down", String(localized: "哪几笔金额最大？")),
                 ("tag", String(localized: "有没有分错类的交易？"))]
            } else {
                [("arrow.left.arrow.right", String(localized: "这个月的钱都去哪了？")),
                 ("equal.circle", String(localized: "余额对不上，帮我找原因")),
                 ("square.on.square", String(localized: "有没有记重的交易？"))]
            }
        case .importEntry:
            [("tag", String(localized: "这笔该归到哪个分类？")),
             ("creditcard", String(localized: "付款账户应该是哪个？")),
             ("square.on.square", String(localized: "账本里是不是已经有这笔了？"))]
        }
    }

    /// The whole question. Amounts are left out while the app hides them.
    func question(_ request: String, amounts: Bool) -> String {
        String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800)) + "\n\n" + context(amounts: amounts)
    }

    private func context(amounts: Bool) -> String {
        switch self {
        case let .transaction(transaction):
            return String(localized: "指的是这笔交易：\(Self.reference(transaction, amounts: amounts))")
        case let .account(account, label, currency):
            return String(localized: "指的是账户「\(Self.short(label))」（\(account)，\(currency)）。")
        case let .importEntry(entry):
            var parts = [entry.date, "「" + Self.short([entry.payee, entry.narration].filter { !$0.isEmpty }.joined(separator: " · ")) + "」"]
            if amounts { parts.append("\(entry.amount) \(entry.currency)") }
            if let source = entry.source, !source.isEmpty { parts.append(String(localized: "来源 \(Self.short(source))")) }
            if let method = entry.method, !method.isEmpty { parts.append(String(localized: "付款方式 \(Self.short(method))")) }
            if let type = entry.transactionType, !type.isEmpty { parts.append(String(localized: "交易类型 \(Self.short(type))")) }
            parts.append(String(localized: "现在的分类 \(entry.categoryAccount.isEmpty ? "-" : entry.categoryAccount)"))
            parts.append(String(localized: "现在的账户 \(entry.fundingAccount.isEmpty ? "-" : entry.fundingAccount)"))
            return String(localized: "指的是正在核对的账单里的一笔：\(parts.joined(separator: "，"))。它还没有写入账本，请只给建议，不要写入，我会在导入页里改。")
        }
    }

    /// One entry as Pilot can find it again: day, names, postings, file and line.
    static func reference(_ transaction: LedgerTransaction, amounts: Bool) -> String {
        let name = short([transaction.payee, transaction.narration].filter { !$0.isEmpty }.joined(separator: " · "))
        let postings = transaction.postings.prefix(4).map { posting in
            let currency = posting.currency ?? "CNY"
            return amounts ? posting.account + " " + MoneyText.format(minorUnits: posting.amount, currency: currency) : posting.account
        }.joined(separator: "，")
        return "\(transaction.date)「\(name)」\(postings)（\(transaction.source.file):\(transaction.source.line)）"
    }

    private static func short(_ text: String) -> String { String(text.prefix(80)) }
}
