import SwiftUI

/// The cards the setup assistant shows in place of a string of questions
/// while it builds a ledger from scratch: opening balances, categories,
/// where the ledger lives, and which bills it imports. The user fills one
/// in; the app edits the draft and sends a summary as the answer.
struct LedgerOnboardingCardView: View {
    let card: LedgerOnboardingCard
    let draft: LedgerOnboardingDraft
    /// The Git token and username for a ledger stored in Git. They stay on
    /// the page and go to the keychain when the ledger is created; neither
    /// is ever in the draft or the conversation.
    @Binding var gitToken: String
    @Binding var gitUser: String
    var disabled = false
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    var body: some View {
        Group {
            switch card.kind {
            case .accounts: LedgerAccountsCard(draft: draft, onSubmit: onSubmit)
            case .balances: LedgerBalancesCard(draft: draft, onSubmit: onSubmit)
            case .categories: LedgerCategoriesCard(card: card, draft: draft, onSubmit: onSubmit)
            case .storage: LedgerStorageCard(draft: draft, gitToken: $gitToken, gitUser: $gitUser, onSubmit: onSubmit)
            case .imports: LedgerImportsCard(draft: draft, onSubmit: onSubmit)
            }
        }
        .disabled(disabled)
    }
}

/// What several of the cards have.
private extension LedgerUISetupItem {
    static func done(_ hint: String, allowed: Bool = true, before: [LedgerUIFormButtons.Button] = [], tap: @escaping () -> Void) -> LedgerUISetupItem {
        LedgerUISetupItem("foot", LedgerUISetupFoot(hint: hint, buttons: before + [
            .init(id: "ai-onboarding-card-done", title: String(localized: "好了"), variant: .primary, held: !allowed,
                  tap: LedgerUIFormAction { _ in tap() }),
        ]))
    }

    static func currency(_ chosen: String, pick: @escaping (String) -> Void) -> LedgerUISetupMenu {
        let codes = LedgerOnboardingDraft.currencies
        return LedgerUISetupMenu(title: chosen, choices: codes, chosen: codes.firstIndex(of: chosen), look: .currency,
                                 spoken: String(localized: "币种 \(chosen)"), choose: LedgerUIFormAction { pick(codes[$0]) })
    }
}

// MARK: Accounts

/// Where the money is: the ledger's currency first, then every built-in
/// bank, wallet, card and loan as chips, the picked ones with their own
/// currency, and a row for anything not built in.
private struct LedgerAccountsCard: View {
    let draft: LedgerOnboardingDraft
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    private static let sections: [AccountTypeCategory] = [.bank, .wallet, .credit, .cash, .wealth, .loan]
    private static let collapsedCount = 8

    @State private var currency = "CNY"
    @State private var picked: [LedgerOnboardingDraft.Account] = []
    @State private var expanded: Set<AccountTypeCategory> = []
    @State private var customName = ""
    @State private var customKind = "bank_card"
    @State private var seeded = false
    @Environment(\.ledgerOnboardingPoke) private var poke

    private var pickedPaths: Set<String> { Set(picked.map(\.account)) }

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ai-onboarding-card-accounts", items: items, spacing: 12))
            .animation(.spring(duration: 0.34, bounce: 0.15), value: picked)
            .animation(.easeOut(duration: 0.18), value: expanded)
            .onAppear {
                guard !seeded else { return }
                seeded = true
                currency = draft.currency.isEmpty ? LedgerOnboardingDraft.regionCurrency() : draft.currency
                picked = draft.accounts
            }
    }

    private var items: [LedgerUISetupItem] {
        var items = [
            LedgerUISetupItem("head", LedgerUISetupHead(title: String(localized: "钱都放在哪"),
                                                        detail: String(localized: "点选你在用的，常见的都在这里；没有的在最下面加。信用卡、花呗这类欠款也一起选上。"))),
            LedgerUISetupItem("currency", LedgerUISetupNote(text: String(localized: "主要用什么货币记账"))),
            LedgerUISetupItem("currencies", LedgerUISetupChips(chips: LedgerOnboardingDraft.currencies.map { code in
                LedgerUISetupChip(id: code, title: code, on: currency == code, tap: LedgerUIFormAction { poke(); currency = code })
            }), gap: 6),
        ]
        for section in Self.sections { items += presetSection(section) }
        // Below the chips, not above them: a pick adds a row here, and
        // above the chips it would push the very chip being tapped down.
        if !picked.isEmpty { items.append(LedgerUISetupItem("picked", LedgerUISetupRows(items: picked.map(pickedRow)))) }
        let able = picked.contains { !$0.isLiability }
        items.append(customRow)
        items.append(.done(able ? String(localized: "已选 \(picked.count) 个") : String(localized: "至少选一个放钱的地方"), allowed: able) {
            onSubmit(.accounts(currency: currency, picked))
        })
        return items
    }

    /// An account picked so far, with its currency.
    private func pickedRow(_ account: LedgerOnboardingDraft.Account) -> LedgerUISetupItem {
        LedgerUISetupItem(account.account, LedgerUISetupAccount(
            name: account.name, detail: LedgerOnboardingDraft.kindTitle(account.kind),
            currency: LedgerUISetupItem.currency(account.currency.isEmpty ? currency : account.currency) { code in
                guard let index = picked.firstIndex(where: { $0.account == account.account }) else { return }
                picked[index].currency = code == currency ? "" : code
            },
            removal: .init(spoken: String(localized: "去掉 \(account.name)"), tap: LedgerUIFormAction {
                picked.removeAll { $0.account == account.account }
            })))
    }

    private struct Choice: Identifiable {
        let preset: AccountPresetItem
        let account: LedgerOnboardingDraft.Account
        var id: String { preset.id }
    }

    /// The presets of one kind, those meant for the ledger's currency first.
    private func presets(_ section: AccountTypeCategory) -> [Choice] {
        let rank: (AccountPresetItem) -> Int = { preset in
            if preset.suggestedCurrency == currency { return 0 }
            if preset.suggestedCurrency == nil { return currency == "CNY" ? 0 : 1 }
            return 2
        }
        let items = AccountPresets.presets(for: section).enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map { $0.element }
        return items.compactMap { preset in
            LedgerOnboardingDraft.account(for: preset, ledgerCurrency: currency).map { Choice(preset: preset, account: $0) }
        }
    }

    private func presetSection(_ section: AccountTypeCategory) -> [LedgerUISetupItem] {
        let all = presets(section)
        guard !all.isEmpty else { return [] }
        let open = expanded.contains(section) || all.count <= Self.collapsedCount + 1
        let shown = open ? all : Array(all.prefix(Self.collapsedCount))
        var chips = shown.map { item in
            LedgerUISetupChip(id: item.id, title: item.account.name, on: pickedPaths.contains(item.account.account),
                              tap: LedgerUIFormAction { poke(); toggle(item.account) })
        }
        if !open {
            chips.append(LedgerUISetupChip(id: "more", title: String(localized: "更多 \(all.count - shown.count) 个"), on: false, adds: true,
                                           tap: LedgerUIFormAction { poke(); expanded.insert(section) }))
        }
        return [
            LedgerUISetupItem("title-\(section)", LedgerUISetupNote(text: section.title)),
            LedgerUISetupItem("chips-\(section)", LedgerUISetupChips(chips: chips), gap: 6),
        ]
    }

    private func toggle(_ account: LedgerOnboardingDraft.Account) {
        if pickedPaths.contains(account.account) {
            picked.removeAll { $0.account == account.account }
        } else if !picked.contains(where: { $0.name == account.name }) {
            // Two accounts cannot share a name.
            picked.append(account)
        }
    }

    private var customRow: LedgerUISetupItem {
        let kinds = LedgerOnboardingDraft.customKinds.map(\.kind)
        return LedgerUISetupItem("custom", LedgerUISetupRows(items: [
            LedgerUISetupItem("add", LedgerUISetupAdd(
                kind: LedgerUISetupMenu(title: LedgerOnboardingDraft.kindTitle(customKind), choices: kinds.map(LedgerOnboardingDraft.kindTitle),
                                        choose: LedgerUIFormAction { customKind = kinds[$0] }),
                placeholder: String(localized: "其他账户，如 工资卡"), text: customName,
                write: LedgerUIFormAction { customName = $0 }, add: LedgerUIFormAction { addCustom() })),
        ]))
    }

    private func addCustom() {
        guard let account = LedgerOnboardingDraft.customAccount(name: customName, kind: customKind, currency: "",
                                                                 taken: pickedPaths),
              !picked.contains(where: { $0.name == account.name }) else { return }
        picked.append(account)
        customName = ""
    }
}

// MARK: Balances

private struct LedgerBalancesCard: View {
    let draft: LedgerOnboardingDraft
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    private enum Start: Hashable { case today, monthStart, custom }

    @State private var amounts: [String: String] = [:]
    @State private var currencies: [String: String] = [:]
    @State private var start: Start = .today
    @State private var date = Date()
    @State private var seeded = false
    @Environment(\.ledgerOnboardingPoke) private var poke

    private var invalid: Set<String> {
        Set(amounts.filter { LedgerOnboardingCardAnswer.normalizedAmount($0.value) == nil }.keys)
    }

    private var startDate: String {
        switch start {
        case .today: ""
        case .monthStart:
            LedgerOnboardingConversation.localDay(Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date())
        case .custom: LedgerOnboardingConversation.localDay(date)
        }
    }

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ai-onboarding-card-balances", items: items))
            .onAppear {
                guard !seeded else { return }
                seeded = true
                amounts = Dictionary(draft.accounts.map { ($0.account, $0.openingBalance) }, uniquingKeysWith: { first, _ in first })
                if !draft.startDate.isEmpty, let parsed = Self.parse(draft.startDate) {
                    start = .custom
                    date = parsed
                }
            }
    }

    private var items: [LedgerUISetupItem] {
        var items = [
            LedgerUISetupItem("head", LedgerUISetupHead(title: String(localized: "现在各有多少"),
                                                        detail: String(localized: "填当前余额，可以带小数；信用卡和贷款填欠多少。币种不对点一下就能改。不确定的先空着，以后对账再补。"))),
            LedgerUISetupItem("accounts", LedgerUISetupRows(items: draft.accounts.map(row))),
            LedgerUISetupItem("since", LedgerUISetupNote(text: String(localized: "从哪天开始记"))),
            LedgerUISetupItem("starts", LedgerUISetupChips(chips: [
                chip("today", String(localized: "今天"), .today), chip("month", String(localized: "本月 1 日"), .monthStart),
                chip("custom", String(localized: "选一天"), .custom),
            ]), gap: 6),
        ]
        if start == .custom {
            items.append(LedgerUISetupItem("day", LedgerUISetupDay(title: String(localized: "期初日期"), date: date, pick: LedgerUIFormAction { date = $0 }), gap: 6))
        }
        let later = LedgerUIFormButtons.Button(id: "ai-onboarding-card-skip", title: String(localized: "先不填"), variant: .quiet, tap: LedgerUIFormAction { _ in
            onSubmit(.balances([:], startDate: startDate, currencies: currencies))
        })
        items.append(.done(invalid.isEmpty ? String(localized: "最多两位小数") : String(localized: "有金额看不懂，标红的再看看"), allowed: invalid.isEmpty, before: [later]) {
            onSubmit(.balances(amounts, startDate: startDate, currencies: currencies))
        })
        return items
    }

    private func chip(_ id: String, _ title: String, _ value: Start) -> LedgerUISetupChip {
        LedgerUISetupChip(id: id, title: title, on: start == value, tap: LedgerUIFormAction { poke(); start = value })
    }

    private func currency(of account: LedgerOnboardingDraft.Account) -> String {
        if let picked = currencies[account.account] { return picked }
        return account.currency.isEmpty ? draft.currency : account.currency
    }

    private func row(_ account: LedgerOnboardingDraft.Account) -> LedgerUISetupItem {
        let kind = LedgerOnboardingDraft.kindTitle(account.kind)
        return LedgerUISetupItem(account.account, LedgerUISetupAccount(
            name: account.name, detail: account.isLiability ? String(localized: "\(kind) · 欠多少") : kind,
            detailSize: LedgerType.note, token: account.isLiability ? .expense : .meta,
            amount: .init(text: amounts[account.account] ?? "", wrong: invalid.contains(account.account),
                          spoken: account.isLiability ? String(localized: "\(account.name) 欠款") : String(localized: "\(account.name) 余额"),
                          write: LedgerUIFormAction { amounts[account.account] = $0 }),
            currency: LedgerUISetupItem.currency(currency(of: account)) { currencies[account.account] = $0 }))
    }

    private static func parse(_ day: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day)
    }
}

// MARK: Categories

/// Every built-in income and expense category, grouped and folded; the
/// ones the assistant picked for the user start ticked, and anything not
/// built in can be typed in.
private struct LedgerCategoriesCard: View {
    let card: LedgerOnboardingCard
    let draft: LedgerOnboardingDraft
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    typealias Item = LedgerOnboardingCard.Suggestion

    @State private var chosen: [Item] = []
    /// The categories that are not built in (the assistant's own, its
    /// suggestions, what the user typed). They keep their chip when
    /// unticked, so a tap off can be undone.
    @State private var extras: [Item] = []
    @State private var expanded: Set<String> = []
    @State private var customName = ""
    @State private var customIncome = false
    @State private var seeded = false
    @Environment(\.ledgerOnboardingPoke) private var poke

    private var chosenPaths: Set<String> { Set(chosen.map(\.account)) }
    private var incomeCount: Int { chosen.filter(\.isIncome).count }
    private var expenseCount: Int { chosen.count - incomeCount }

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ai-onboarding-card-categories", items: items, spacing: 12))
            .animation(.spring(duration: 0.3, bounce: 0.12), value: chosen)
            .animation(.easeOut(duration: 0.18), value: expanded)
            .onAppear(perform: seed)
    }

    private var items: [LedgerUISetupItem] {
        let whole = incomeCount > 0 && expenseCount > 0
        let head = LedgerUISetupItem("head", LedgerUISetupHead(title: String(localized: "收支分类"),
                                                               detail: String(localized: "已经按你的情况勾了一组。展开分组可以多选，点掉不要的；没有的在最下面加。")))
        return [head] + side(income: false) + side(income: true) + [
            customRow,
            .done(whole ? String(localized: "收入 \(incomeCount) · 支出 \(expenseCount)") : String(localized: "收入和支出各选至少一个"), allowed: whole) {
                let inDraft = Set((draft.incomeCategories + draft.expenseCategories).map(\.account))
                onSubmit(.categories(kept: chosenPaths.intersection(inDraft), added: chosen.filter { !inDraft.contains($0.account) }))
            },
        ]
    }

    private static let presetPaths: Set<String> = Set(CategoryPresets.sections.flatMap { section in
        section.items.map { LedgerOnboardingCard.path(section, $0) }
    })

    private func seed() {
        guard !seeded else { return }
        seeded = true
        let fromDraft = draft.expenseCategories.map { Item(kind: "expense", name: $0.name, account: $0.account) }
            + draft.incomeCategories.map { Item(kind: "income", name: $0.name, account: $0.account) }
        chosen = fromDraft.isEmpty ? LedgerOnboardingCard.defaultCategories : fromDraft
        var own = chosen.filter { !Self.presetPaths.contains($0.account) }
        for item in card.suggested where !own.contains(where: { $0.account == item.account }) && !chosenPaths.contains(item.account)
            && !Self.presetPaths.contains(item.account) {
            own.append(item)
        }
        extras = own
        let paths = Set(chosen.map(\.account))
        expanded = Set(CategoryPresets.sections.filter { section in
            section.items.contains { paths.contains(LedgerOnboardingCard.path(section, $0)) }
        }.map(\.id))
    }

    private func side(income: Bool) -> [LedgerUISetupItem] {
        // Not built in: the assistant's own or typed by the user, kept in
        // place whether ticked or not.
        let own = extras.filter { $0.isIncome == income }, name = income ? "income" : "expense"
        var items = [
            LedgerUISetupItem(name, LedgerUISetupNote(text: income ? String(localized: "收入 \(incomeCount)") : String(localized: "支出 \(expenseCount)"),
                                                      token: .ink, strong: true)),
        ]
        if !own.isEmpty {
            items.append(LedgerUISetupItem("\(name)-own", LedgerUISetupChips(chips: own.map { item in
                let on = chosenPaths.contains(item.account)
                return LedgerUISetupChip(id: item.id, title: item.name, on: on, adds: !on, tap: LedgerUIFormAction { poke(); toggle(item) })
            }), gap: 8))
        }
        items.append(LedgerUISetupItem("\(name)-groups", LedgerUISetupRows(items: CategoryPresets.sections(for: income ? .income : .expense).map { group($0, income: income) }), gap: 8))
        return items
    }

    private func group(_ section: CategorySectionPreset, income: Bool) -> LedgerUISetupItem {
        let items = section.items.map { Item(kind: income ? "income" : "expense", name: $0.name,
                                             account: LedgerOnboardingCard.path(section, $0)) }
        let paths = chosenPaths
        let count = items.filter { paths.contains($0.account) }.count
        let open = expanded.contains(section.id)
        return LedgerUISetupItem(section.id, LedgerUISetupGroup(
            title: section.name, symbol: section.icon, count: count > 0 ? "\(count)/\(items.count)" : nil, open: open,
            chips: open ? items.map { item in
                LedgerUISetupChip(id: item.id, title: item.name, on: paths.contains(item.account), tap: LedgerUIFormAction { poke(); toggle(item) })
            } : [],
            turn: LedgerUIFormAction { expanded.formSymmetricDifference([section.id]) }))
    }

    private func toggle(_ item: Item) {
        if chosenPaths.contains(item.account) {
            chosen.removeAll { $0.account == item.account }
        } else if !chosen.contains(where: { $0.isIncome == item.isIncome && $0.name == item.name }) {
            // Two categories on one side cannot share a name.
            chosen.append(item)
        }
    }

    private var customRow: LedgerUISetupItem {
        let kinds = [String(localized: "支出"), String(localized: "收入")]
        return LedgerUISetupItem("custom", LedgerUISetupRows(items: [
            LedgerUISetupItem("add", LedgerUISetupAdd(
                kind: LedgerUISetupMenu(title: kinds[customIncome ? 1 : 0], choices: kinds, choose: LedgerUIFormAction { customIncome = $0 == 1 }),
                placeholder: String(localized: "其他分类，如 猫粮"), text: customName,
                write: LedgerUIFormAction { customName = $0 }, add: LedgerUIFormAction { addCustom() })),
        ]))
    }

    private func addCustom() {
        let taken = chosenPaths.union(extras.map(\.account)).union((draft.incomeCategories + draft.expenseCategories).map(\.account))
        guard let category = LedgerOnboardingDraft.customCategory(name: customName, income: customIncome, taken: taken),
              !(chosen + extras).contains(where: { $0.isIncome == customIncome && $0.name == category.name }) else { return }
        let item = Item(kind: customIncome ? "income" : "expense", name: category.name, account: category.account)
        chosen.append(item)
        extras.append(item)
        customName = ""
    }
}

// MARK: Storage

private struct LedgerStorageCard: View {
    let draft: LedgerOnboardingDraft
    @Binding var gitToken: String
    @Binding var gitUser: String
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    @State private var storage = "device"
    @State private var remote = ""
    @State private var seeded = false
    /// Shown only on builds and devices that can reach the app's iCloud.
    @State private var iCloudAvailable = false

    /// The address as it will be stored: HTTPS, no credentials.
    private var address: String? {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("@"), let found = LedgerSetupScript.gitRepository(in: text) else { return nil }
        return found
    }

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ai-onboarding-card-storage", items: items))
            .animation(.easeOut(duration: 0.18), value: storage)
            .onAppear {
                guard !seeded else { return }
                seeded = true
                if draft.storage == "git" {
                    storage = "git"
                    remote = draft.remote
                } else if draft.storage == "icloud" {
                    storage = "icloud"
                }
            }
            .task {
                iCloudAvailable = await LedgerICloud.available()
                if !iCloudAvailable, storage == "icloud" { storage = "device" }
            }
    }

    private var items: [LedgerUISetupItem] {
        let git = storage == "git"
        var items = [
            LedgerUISetupItem("head", LedgerUISetupHead(title: String(localized: "账本放在哪"))),
            option("device", title: String(localized: "只存在这台设备上"),
                   detail: String(localized: "最简单。之后随时可以在设置里接 Git 或 iCloud。"), symbol: "iphone"),
        ]
        if iCloudAvailable {
            items.append(option("icloud", title: String(localized: "存进 iCloud"),
                                detail: String(localized: "同一个 Apple 账户的 iPhone、iPad 自动同步，不用准备什么。"), symbol: "icloud"))
        }
        items.append(option("git", title: String(localized: "同步到 Git 仓库"),
                            detail: String(localized: "准备一个空仓库，建好后自动推上去，电脑上也能用。"), symbol: "arrow.triangle.branch"))
        if git {
            items.append(LedgerUISetupItem("fields", LedgerUISetupRows(items: [
                field("remote", String(localized: "地址"), String(localized: "https://github.com/你/账本"), $remote, kind: .address, id: "ai-onboarding-storage-remote"),
                field("token", String(localized: "令牌"), String(localized: "有写入权限的访问令牌"), $gitToken, kind: .secret),
                field("user", String(localized: "用户名"), String(localized: "可不填"), $gitUser),
            ])))
        }
        items.append(.done(git ? String(localized: "令牌只存钥匙串，不进对话") : "", allowed: !git || address != nil) {
            onSubmit(git ? .storage("git", remote: address ?? "") : .storage(storage, remote: ""))
        })
        return items
    }

    private func option(_ value: String, title: String, detail: String, symbol: String) -> LedgerUISetupItem {
        LedgerUISetupItem(value, LedgerUISetupOption(id: "ai-onboarding-storage-\(value)", title: title, detail: detail, symbol: symbol,
                                                     on: storage == value, tap: LedgerUIFormAction { storage = value }))
    }

    private func field(_ name: String, _ label: String, _ placeholder: String, _ text: Binding<String>,
                       kind: LedgerUIFormField.Kind = .code, id: String? = nil) -> LedgerUISetupItem {
        LedgerUISetupItem(name, LedgerUISetupField(id: id, label: label, width: 52, placeholder: placeholder, text: text.wrappedValue, kind: kind,
                                                   write: LedgerUIFormAction { text.wrappedValue = $0 }))
    }
}

// MARK: Imports

/// Which bills come in, and for the wallets, which cards they are linked to:
/// an Alipay or WeChat bill names the card that paid (招商银行储蓄卡(1234)),
/// so the import rules can only put it on the right account if they know
/// which cards the person linked and, for two cards of a bank, their tails.
private struct LedgerImportsCard: View {
    let draft: LedgerOnboardingDraft
    let onSubmit: (LedgerOnboardingCardAnswer) -> Void

    @State private var channels: Set<String> = []
    @State private var links: [String: Set<String>] = [:]
    @State private var tails: [String: String] = [:]
    @State private var seeded = false
    @Environment(\.ledgerOnboardingPoke) private var poke

    private var wallets: [String] { LedgerOnboardingDraft.wallets.filter(channels.contains) }
    private var cards: [LedgerOnboardingDraft.Account] { draft.cards }
    private var asksAboutCards: Bool { !wallets.isEmpty && !cards.isEmpty }

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ai-onboarding-card-imports", items: items))
            .animation(.spring(duration: 0.4, bounce: 0.2), value: asksAboutCards)
            .animation(.spring(duration: 0.3, bounce: 0.25), value: links)
            .onAppear {
                guard !seeded else { return }
                seeded = true
                channels = Set(draft.importChannels)
                for card in draft.cards {
                    links[card.account] = Set(card.payVia)
                    if !card.tail.isEmpty { tails[card.account] = card.tail }
                }
                if !draft.cardsBound { preselect(wallets) }
            }
    }

    private var items: [LedgerUISetupItem] {
        var items = [
            LedgerUISetupItem("head", LedgerUISetupHead(title: String(localized: "平时导入哪些账单"),
                                                        detail: draft.importChannels.contains { $0 != LedgerImportChannelRegistry.manual }
                                                            ? String(localized: "已经按你的账户勾好了。勾上的会在建账时备好导入规则，之后把账单文件发给 Pilot 就行；还有别的来源就补上。")
                                                            : String(localized: "选了的会先备好导入规则，到时把账单文件发给 Pilot 就行。"))),
            LedgerUISetupItem("channels", LedgerUISetupChips(chips: LedgerOnboardingDraft.channels.map { channel in
                LedgerUISetupChip(id: channel, title: LedgerOnboardingDraft.channelTitle(channel), on: channels.contains(channel),
                                  tap: LedgerUIFormAction { poke(); toggle(channel) })
            })),
        ]
        if asksAboutCards {
            let names = wallets.map(LedgerOnboardingDraft.channelTitle).joined(separator: String(localized: "、"))
            let loose = ambiguous
            items += [
                LedgerUISetupItem("linked", LedgerUISetupNote(text: String(localized: "\(names)绑了哪些卡"), token: .ink, strong: true, symbol: "link")),
                LedgerUISetupItem("why", LedgerUISetupNote(text: String(localized: "账单按“招商银行储蓄卡(1234)”这样认卡，对上了才会自动记到对的账户。同一家银行有两张卡，就填尾号。"), lineSpacing: 2), gap: 8),
                LedgerUISetupItem("cards", LedgerUISetupRows(items: cards.map { cardRow($0, needsTail: loose.contains($0.account)) }), gap: 8),
            ]
        }
        items.append(.done(hint) {
            onSubmit(.imports(LedgerOnboardingDraft.channels.filter(channels.contains), cards: asksAboutCards ? answer : nil))
        })
        return items
    }

    private var hint: String {
        if asksAboutCards {
            return linkedCount == 0
                ? String(localized: "点一下，告诉我哪张卡绑了哪个钱包")
                : ambiguous.isEmpty ? String(localized: "已绑 \(linkedCount) 张卡") : String(localized: "同一类有几张卡，填尾号才分得清")
        }
        return channels.isEmpty ? String(localized: "不选就是都手动记") : String(localized: "已选 \(channels.count) 项")
    }

    private var linkedCount: Int { cards.filter { !(links[$0.account] ?? []).isEmpty }.count }

    /// Cards that share a kind with another linked card and have no tail: the
    /// bill could mean either, so the tail field asks for attention.
    private var ambiguous: Set<String> {
        var result = Set<String>()
        for group in [cards.filter { !$0.isLiability }, cards.filter(\.isLiability)] {
            let linked = group.filter { !(links[$0.account] ?? []).isEmpty }
            guard linked.count > 1 else { continue }
            for card in linked where (tails[card.account] ?? "").count != 4 { result.insert(card.account) }
        }
        return result
    }

    private var answer: [String: LedgerOnboardingCardAnswer.CardLink] {
        Dictionary(uniqueKeysWithValues: cards.map { card in
            let tail = (tails[card.account] ?? "")
            return (card.account, .init(payVia: LedgerOnboardingDraft.wallets.filter { (links[card.account] ?? []).contains($0) },
                                        tail: tail.count == 4 ? tail : ""))
        })
    }

    private func toggle(_ channel: String) {
        if channels.contains(channel) {
            channels.remove(channel)
            for key in links.keys { links[key]?.remove(channel) }
        } else {
            channels.insert(channel)
            if LedgerOnboardingDraft.wallets.contains(channel) { preselect([channel]) }
        }
    }

    /// A kind with a single card is linked to the wallet by default: there is
    /// nothing to tell apart, and the person can still untick it.
    private func preselect(_ picked: [String]) {
        for group in [cards.filter { !$0.isLiability }, cards.filter(\.isLiability)] where group.count == 1 {
            for wallet in picked { links[group[0].account, default: []].insert(wallet) }
        }
    }

    private func cardRow(_ card: LedgerOnboardingDraft.Account, needsTail: Bool) -> LedgerUISetupItem {
        let linked = links[card.account] ?? []
        return LedgerUISetupItem(card.account, LedgerUISetupLink(
            name: card.name, detail: LedgerOnboardingDraft.kindTitle(card.kind),
            wallets: wallets.map { wallet in
                LedgerUISetupChip(id: wallet, title: LedgerOnboardingDraft.channelTitle(wallet), on: linked.contains(wallet),
                                  identifier: "ai-onboarding-link-\(card.account)-\(wallet)", tap: LedgerUIFormAction {
                    poke()
                    links[card.account, default: []].formSymmetricDifference([wallet])
                })
            },
            tail: linked.isEmpty ? nil : .init(
                id: "ai-onboarding-tail-\(card.account)", text: tails[card.account] ?? "", needed: needsTail,
                note: needsTail ? String(localized: "和另一张分开，填一下") : String(localized: "可不填"),
                write: LedgerUIFormAction { tails[card.account] = $0 })))
    }
}
