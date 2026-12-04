import Foundation

/// The payment methods an import preview mentions (余额宝, 招商银行储蓄卡(1234),
/// 花呗 ...) and the account each one books to. The import page lists them
/// before the entries so a wallet or card the ledger does not have yet is
/// created there, with the import, instead of being opened up front.
struct ImportFundingGroup: Identifiable, Equatable {
    /// The payment method as the bill spells it; empty when the bill names none.
    let method: String
    let entryIDs: [String]
    /// The funding account most of the group's entries book to now.
    let account: String

    var id: String { method }
    var count: Int { entryIDs.count }
}

/// A payment method the person mapped to an account, remembered as a
/// `methodAccount` rule in the channel's configuration.
struct ImportRememberedRule: Equatable, Hashable, Sendable {
    let method: String
    let account: String
}

/// What an import writes besides its entries: the accounts it opens, and the
/// payment-method rules it remembers. Staged with the entries as one change.
struct ImportAdditions: Equatable, Sendable {
    var openings: [LedgerAccountInput] = []
    var rules: [ImportRememberedRule] = []
    /// The channel configuration file the rules go into, and its section.
    var configPath: String?
    var configSection: String?

    var isEmpty: Bool { openings.isEmpty && (rules.isEmpty || configPath == nil) }
}

enum ImportFundingMapping {
    // MARK: Grouping

    static func groups(_ entries: [LedgerImportEntry]) -> [ImportFundingGroup] {
        var order: [String] = []
        var byMethod: [String: [LedgerImportEntry]] = [:]
        for entry in entries where ImportEntryAccounts.isFunding(entry.fundingAccount)
            || ImportReviewQueue.isMissingAccount(entry.fundingAccount) {
            let key = (entry.method ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if byMethod[key] == nil { order.append(key) }
            byMethod[key, default: []].append(entry)
        }
        return order.map { key in
            let members = byMethod[key] ?? []
            var tally: [String: Int] = [:]
            for entry in members { tally[entry.fundingAccount, default: 0] += 1 }
            // Ties keep the first account seen, so the row does not flicker.
            let top = members.map(\.fundingAccount).reduce(into: [String]()) { seen, account in
                if !seen.contains(account) { seen.append(account) }
            }.max { (tally[$0] ?? 0) < (tally[$1] ?? 0) } ?? ""
            return ImportFundingGroup(method: key, entryIDs: members.map(\.id), account: top)
        }
        .sorted { $0.count > $1.count }
    }

    /// A group needs the person when its account is one the ledger does not
    /// have, or one the bill never named.
    static func needsAttention(_ group: ImportFundingGroup, open: Set<String>) -> Bool {
        ImportReviewQueue.isMissingAccount(group.account) || !open.contains(group.account)
    }

    // MARK: Suggestions

    struct Suggestion: Equatable {
        let account: String
        let alias: String
        /// The account without a card number, used to find a ledger account
        /// opened for the bank as a whole.
        let baseAccount: String?
    }

    /// What a payment method most likely is, as an account the ledger could
    /// open. Nil for a method this does not recognise: the person picks one.
    static func suggestion(forMethod raw: String, provider: String) -> Suggestion? {
        let text = normalized(raw)
        guard !text.isEmpty, text != "/" else { return nil }
        switch text {
        case "余额宝":
            return .init(account: "Assets:Wallet:Alipay:YuEBao", alias: "余额宝", baseAccount: nil)
        case "零钱通":
            return .init(account: "Assets:Wallet:WeChat:LingQianTong", alias: "微信零钱通", baseAccount: nil)
        case "零钱":
            return .init(account: "Assets:Wallet:WeChat:LingQian", alias: "微信零钱", baseAccount: nil)
        case "余额", "账户余额":
            guard provider == "alipay" else { return nil }
            return .init(account: "Assets:Wallet:Alipay:Balance", alias: "支付宝余额", baseAccount: nil)
        case "花呗":
            return .init(account: "Liabilities:CreditCard:Huabei", alias: "蚂蚁花呗", baseAccount: nil)
        case "京东白条", "白条":
            return .init(account: "Liabilities:CreditCard:Baitiao", alias: "京东白条", baseAccount: nil)
        case "美团月付":
            return .init(account: "Liabilities:CreditCard:MeituanYuefu", alias: "美团月付", baseAccount: nil)
        default:
            return cardSuggestion(text)
        }
    }

    /// 招商银行储蓄卡(1234), 中信银行信用卡(5678), 招商银行(1234).
    private static func cardSuggestion(_ text: String) -> Suggestion? {
        var name = text
        var last4: String?
        if let open = name.lastIndex(of: "("), name.hasSuffix(")") {
            let digits = String(name[name.index(after: open)..<name.index(before: name.endIndex)])
            if digits.count >= 3, digits.count <= 4, digits.allSatisfy(\.isNumber) {
                last4 = digits
                name = String(name[..<open])
            }
        }
        var isCredit = false
        for kind in ["信用卡", "储蓄卡", "借记卡"] where name.hasSuffix(kind) {
            isCredit = kind == "信用卡"
            name = String(name.dropLast(kind.count))
        }
        name = name.trimmingCharacters(in: .whitespaces)
        // A bare bank name needs a card number or a card word to be a card
        // and not, say, a merchant's balance.
        let hadCardWord = name != text.trimmingCharacters(in: .whitespaces)
        let isCard = last4 != nil || hadCardWord || name.hasSuffix("银行")
        guard isCard, !name.isEmpty, name != "银行" else { return nil }
        let category: AccountTypeCategory = isCredit ? .credit : .bank
        let base = BeancountNaming.buildAccountPath(category: category, preset: nil, customName: name)
        let account = last4.map { BeancountNaming.buildAccountPath(category: category, preset: nil, customName: name, detail: $0) } ?? base
        let alias = name + (isCredit ? "信用卡" : "储蓄卡") + (last4.map { " " + $0 } ?? "")
        return .init(account: account, alias: alias, baseAccount: last4 == nil ? nil : base)
    }

    /// The ledger's own account for a suggestion, if it has one: the exact
    /// path, else the bank's account opened without a card number.
    static func existingAccount(for suggestion: Suggestion, open: Set<String>) -> String? {
        if open.contains(suggestion.account) { return suggestion.account }
        if let base = suggestion.baseAccount, open.contains(base) { return base }
        return nil
    }

    private static func normalized(_ raw: String) -> String {
        raw.replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Applying

    /// Books every entry of the group to `account`. Entries that are not a
    /// plain two-posting entry are left as they are and counted.
    static func applying(account: String, to group: ImportFundingGroup,
                         entries: [LedgerImportEntry]) -> (entries: [LedgerImportEntry], skipped: Int) {
        let ids = Set(group.entryIDs)
        var skipped = 0
        let updated = entries.map { entry -> LedgerImportEntry in
            guard ids.contains(entry.id) else { return entry }
            if let changed = ImportEntryAccounts.applying(category: entry.categoryAccount, funding: account, to: entry,
                                                          allowed: [account, entry.categoryAccount]) {
                return changed
            }
            skipped += 1
            return entry
        }
        return (updated, skipped)
    }

    // MARK: Opening accounts

    /// The accounts to open with the import: the funding accounts a written
    /// entry books to that the ledger does not have, dated early enough for the
    /// earliest entry. `aliases` names the ones the person chose to create;
    /// the rest (a rule in the channel's configuration named them) keep the
    /// last path segment.
    static func openings(written: [LedgerImportEntry], open: Set<String>,
                         aliases: [String: String]) -> [LedgerAccountInput] {
        guard let first = written.map(\.date).min() else { return [] }
        var result: [LedgerAccountInput] = []
        var seen = Set<String>()
        for entry in written {
            let account = entry.fundingAccount
            guard ImportEntryAccounts.isFunding(account), !ImportReviewQueue.isMissingAccount(account),
                  !open.contains(account), seen.insert(account).inserted else { continue }
            let alias = aliases[account] ?? account.split(separator: ":").last.map(String.init) ?? account
            result.append(LedgerAccountInput(date: first, account: account, alias: alias, currency: entry.currency))
        }
        return result.sorted { $0.account < $1.account }
    }

    /// The rules to remember: methods the person mapped by hand that a written
    /// entry still books to.
    static func remembered(mappings: [String: String], written: [LedgerImportEntry]) -> [ImportRememberedRule] {
        let used = Set(written.map(\.fundingAccount))
        return mappings.compactMap { method, account in
            method.isEmpty || !used.contains(account) ? nil : ImportRememberedRule(method: method, account: account)
        }
        .sorted { $0.method < $1.method }
    }
}

/// Writes remembered payment-method rules into a channel's configuration
/// file. The converter applies every matching rule in order and a later one
/// overrides an earlier one, so a rule appended last wins over the rules a
/// ledger started with.
enum ImportConfigRules {
    /// The file with `rules` appended under `section` (`alipay`, `wechat`).
    /// Nil when the section's rules are written in a form this does not edit.
    static func appending(_ rules: [ImportRememberedRule], section: String, to content: String) -> String? {
        guard !rules.isEmpty else { return content }
        var lines = content.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        func isTopLevel(_ line: String) -> Bool {
            guard let first = line.first else { return false }
            return first != " " && first != "\t" && first != "#" && first != "-"
        }
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

        guard let top = lines.firstIndex(of: section + ":") else {
            let block = blocks(rules, itemIndent: 4)
            var out = lines
            if !out.isEmpty, out.last != "" { out.append("") }
            out += [section + ":", "  rules:"] + block
            return out.joined(separator: "\n") + "\n"
        }
        var end = lines.count
        for index in (top + 1)..<lines.count where isTopLevel(lines[index]) { end = index; break }
        var rulesAt: Int?
        for index in (top + 1)..<end {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "rules:" { rulesAt = index; break }
            if trimmed.hasPrefix("rules:") { return nil }
        }
        guard let rulesAt else {
            var insertAt = end
            while insertAt > top + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
            lines.insert(contentsOf: ["  rules:"] + blocks(rules, itemIndent: 4), at: insertAt)
            return lines.joined(separator: "\n") + "\n"
        }
        // The list ends at the first line back at the key's own level that is
        // not one of its items.
        var listEnd = end
        for index in (rulesAt + 1)..<end {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if indent(line) <= indent(lines[rulesAt]), !trimmed.hasPrefix("-") { listEnd = index; break }
        }
        let itemIndent = (rulesAt + 1..<listEnd).lazy
            .first { lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("-") }
            .map { indent(lines[$0]) } ?? 4
        let existing = lines[(rulesAt + 1)..<listEnd].joined(separator: "\n")
        let missing = rules.filter { !existing.contains(block(for: $0, itemIndent: itemIndent).joined(separator: "\n")) }
        guard !missing.isEmpty else { return content }
        var insertAt = listEnd
        while insertAt > rulesAt + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
        lines.insert(contentsOf: blocks(missing, itemIndent: itemIndent), at: insertAt)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func blocks(_ rules: [ImportRememberedRule], itemIndent: Int) -> [String] {
        rules.flatMap { block(for: $0, itemIndent: itemIndent) }
    }

    private static func block(for rule: ImportRememberedRule, itemIndent: Int) -> [String] {
        let pad = String(repeating: " ", count: itemIndent)
        let inner = pad + "  "
        return [pad + "- method: " + quoted(rule.method), inner + "fullMatch: true",
                inner + "methodAccount: " + rule.account]
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
