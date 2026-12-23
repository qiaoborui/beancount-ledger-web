import Foundation

/// One heading of the 分类管理 page and the categories under it.
struct LedgerCategoryGroup: Identifiable, Equatable, Sendable {
    /// The subject's first path segment under 支出 / 收入, such as `Food`;
    /// empty for the group of categories that stand alone.
    let section: String
    let title: String
    let rows: [LedgerAccount]

    var id: String { section }
}

/// What the 分类管理 page lists: the ledger's `Expenses:` or `Income:`
/// accounts, filtered by a search, grouped by their first-level subject, with
/// the symbol and heading each group and category is drawn with.
enum LedgerCategoryList {
    static let fallbackIcon = "tag"

    /// The accounts of `kind` that match `query` by label, path or alias.
    static func accounts(_ accounts: [LedgerAccount], kind: CategoryKind, query: String) -> [LedgerAccount] {
        let prefix = kind.rawValue + ":"
        let ofKind = accounts.filter { $0.account.hasPrefix(prefix) }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ofKind }
        return ofKind.filter {
            $0.label.localizedCaseInsensitiveContains(query)
                || $0.account.localizedCaseInsensitiveContains(query)
                || ($0.alias?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// `accounts` grouped by first-level subject: the presets' subjects in
    /// their own order, then the rest by path. Subjects that are a single
    /// first-level category (`Expenses:Gym`) share one last group, so a flat
    /// ledger is one grid rather than a heading per category.
    static func groups(_ accounts: [LedgerAccount], kind: CategoryKind) -> [LedgerCategoryGroup] {
        var grouped: [String: [LedgerAccount]] = [:]
        for account in accounts {
            grouped[section(ofAccount: account.account, kind: kind), default: []].append(account)
        }
        let alone = grouped.filter { $0.value.count == 1 && $0.value[0].account == "\(kind.rawValue):\($0.key)" }
        let order = CategoryPresets.sections(for: kind).map(\.code)
        func rank(_ section: String) -> Int { order.firstIndex(of: section) ?? order.count }
        func sorted(_ sections: some Sequence<String>) -> [String] {
            sections.sorted { (rank($0), $0) < (rank($1), $1) }
        }
        var groups = sorted(grouped.keys.filter { alone[$0] == nil }).map { key in
            let rows = grouped[key, default: []].sorted { $0.account < $1.account }
            let root = rows.first { $0.account == "\(kind.rawValue):\(key)" }
            let known = preset(key, kind: kind)?.name
            return LedgerCategoryGroup(section: key, title: known ?? root?.label ?? key, rows: rows)
        }
        if !alone.isEmpty {
            groups.append(LedgerCategoryGroup(
                section: "", title: groups.isEmpty ? String(localized: "全部分类") : String(localized: "单独分类"),
                rows: sorted(alone.keys).flatMap { alone[$0] ?? [] }))
        }
        return groups
    }

    /// The first path segment under 支出 / 收入.
    static func section(ofAccount account: String, kind: CategoryKind) -> String {
        String(account.dropFirst(kind.rawValue.count + 1).split(separator: ":").first ?? "Other")
    }

    private static func preset(_ section: String, kind: CategoryKind) -> CategorySectionPreset? {
        CategoryPresets.sections(for: kind).first { $0.code == section }
    }

    /// The preset's name for a subject the presets know (餐饮美食), else the path segment.
    static func title(forSection section: String, kind: CategoryKind) -> String {
        preset(section, kind: kind)?.name ?? section
    }

    /// The subject 新建分类 opens on for a group's 添加: the preset, or one
    /// made from the ledger's own subject. nil for categories that stand alone.
    static func newCategorySection(for group: LedgerCategoryGroup, kind: CategoryKind) -> CategorySectionPreset? {
        guard !group.section.isEmpty else { return nil }
        return preset(group.section, kind: kind)
            ?? CategorySectionPreset(id: "ledger_\(group.section)", name: group.title, code: group.section,
                                     kind: kind, icon: fallbackIcon, items: [])
    }

    /// The symbol a category is drawn with: the one picked for it, else its
    /// preset's, else one its name suggests, else its subject's, else a tag.
    static func icon(for account: LedgerAccount, kind: CategoryKind) -> String {
        if let picked = account.icon, CategoryIconCatalog.contains(picked) { return picked }
        return icon(forAccount: account.account, label: account.label, kind: kind)
    }

    static func icon(forAccount account: String, label: String = "", kind: CategoryKind) -> String {
        let parts = account.dropFirst(kind.rawValue.count + 1).split(separator: ":").map(String.init)
        let section = parts.first.flatMap { preset($0, kind: kind) }
        if parts.count > 1, let item = section?.items.first(where: { $0.code == parts[1] }) { return item.icon }
        if parts.count == 1, let section { return section.icon }
        return CategoryIconCatalog.suggestion(for: label) ?? section?.icon ?? fallbackIcon
    }

    /// The alias a rename writes. A label is the part of the alias before its
    /// first "/", so whatever follows (another language, a search word) stays.
    static func alias(renaming account: LedgerAccount, to name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let alias = account.alias, let slash = alias.firstIndex(of: "/") else { return name }
        return name + alias[slash...]
    }

    /// Whether `name` can be a category's name: something, and no "/", which
    /// would cut the label short.
    static func isValidName(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !name.contains("/") && !name.contains(where: \.isNewline)
    }

    /// The operation saving an edited name and symbol writes; nil when neither changed.
    static func edit(_ account: LedgerAccount, name: String, icon: String, kind: CategoryKind,
                     date: String) -> LedgerAccountOperation? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = name == account.label ? nil : alias(renaming: account, to: name)
        let icon = icon == self.icon(for: account, kind: kind) ? nil : icon
        guard alias != nil || icon != nil else { return nil }
        return LedgerAccountOperation(kind: .update, date: date, account: account.account, alias: alias, icon: icon)
    }

    /// What Pilot is asked, from the request typed on the page. It names the
    /// category by path, and asks for the plan first: with automatic writing
    /// on, a merge would otherwise reach the ledger unseen.
    static func pilotQuestion(_ request: String, about account: LedgerAccount?) -> String {
        let request = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        let plan = String(localized: "先列出要改的分类和受影响的交易数，等我确认后再写入账本。")
        guard let account else { return String(localized: "帮我修改收支分类：\(request)") + "\n" + plan }
        return String(localized: "帮我修改分类「\(account.label)」（\(account.account)）：\(request)") + "\n" + plan
    }
}

/// The symbols a category can be drawn with, by theme.
enum CategoryIconCatalog {
    static let icons: [String] = [
        // 吃喝
        "fork.knife", "takeoutbag.and.cup.and.straw", "cup.and.saucer.fill", "carrot.fill", "birthday.cake.fill", "wineglass.fill",
        // 购物
        "bag.fill", "cart.fill", "basket.fill", "tshirt.fill", "sparkles", "scissors",
        // 出行
        "car.fill", "tram.fill", "bus.fill", "bicycle", "airplane", "fuelpump.fill",
        // 居家
        "house.fill", "bolt.fill", "drop.fill", "wifi", "washer.fill", "wrench.and.screwdriver.fill",
        // 娱乐与数码
        "gamecontroller.fill", "film.fill", "music.note", "camera.fill", "laptopcomputer", "iphone",
        // 健康、学习
        "pills.fill", "cross.case.fill", "figure.run", "dumbbell.fill", "book.fill", "graduationcap.fill",
        // 人与宠物
        "gift.fill", "heart.fill", "person.2.fill", "figure.and.child.holdinghands", "pawprint.fill", "leaf.fill",
        // 钱与其他
        "banknote.fill", "briefcase.fill", "chart.line.uptrend.xyaxis", "percent", "shield.fill", "tag",
    ]

    private static let known = Set(icons).union(CategoryPresets.sections.flatMap { [$0.icon] + $0.items.map(\.icon) })

    static func contains(_ icon: String) -> Bool { known.contains(icon) }

    /// The catalogue, led by `current` when it is a preset's own symbol.
    static func choices(including current: String) -> [String] {
        icons.contains(current) ? icons : [current] + icons
    }

    /// Words of a name and the symbol they suggest, the more specific first.
    private static let words: [([String], String)] = [
        (["酒店", "住宿", "hotel"], "bed.double.fill"),
        (["咖啡", "奶茶", "coffee", "tea"], "cup.and.saucer.fill"),
        (["外卖", "takeaway", "takeout"], "takeoutbag.and.cup.and.straw"),
        (["买菜", "生鲜", "水果", "食材", "grocer"], "carrot.fill"),
        (["零食", "甜品", "蛋糕", "snack"], "birthday.cake.fill"),
        (["酒", "聚会", "请客", "wine"], "wineglass.fill"),
        (["宠物", "猫", "狗", "pet"], "pawprint.fill"),
        (["健身", "私教", "瑜伽", "gym", "fitness"], "dumbbell.fill"),
        (["运动", "跑步", "sport"], "figure.run"),
        (["餐", "饭", "吃", "food", "dining", "meal"], "fork.knife"),
        (["地铁", "公交", "交通", "火车", "高铁", "transit", "subway"], "tram.fill"),
        (["机票", "旅行", "旅游", "travel", "flight"], "airplane"),
        (["加油", "充电", "fuel"], "fuelpump.fill"),
        (["骑行", "单车", "自行车", "bike"], "bicycle"),
        (["打车", "停车", "车", "taxi"], "car.fill"),
        (["房", "物业", "家居", "rent", "housing"], "house.fill"),
        (["电费", "水电", "燃气", "utilit"], "bolt.fill"),
        (["宽带", "网费", "internet"], "wifi"),
        (["话费", "手机", "phone"], "iphone"),
        (["数码", "电脑", "软件", "digital", "software"], "laptopcomputer"),
        (["游戏", "game"], "gamecontroller.fill"),
        (["电影", "影音", "会员", "movie"], "film.fill"),
        (["音乐", "music"], "music.note"),
        (["摄影", "photo"], "camera.fill"),
        (["衣", "鞋", "服饰", "cloth"], "tshirt.fill"),
        (["美妆", "护肤", "beauty"], "sparkles"),
        (["理发", "美发", "hair"], "scissors"),
        (["孩子", "育儿", "宝宝", "亲子", "kid", "child", "baby"], "figure.and.child.holdinghands"),
        (["药", "pharma"], "pills.fill"),
        (["医", "体检", "health", "medical"], "cross.case.fill"),
        (["书", "阅读", "book"], "book.fill"),
        (["课", "学", "培训", "educat"], "graduationcap.fill"),
        (["礼", "红包", "gift"], "gift.fill"),
        (["保险", "insurance"], "shield.fill"),
        (["利息", "手续费", "税", "interest", "fee", "tax"], "percent"),
        (["理财", "投资", "基金", "分红", "invest", "dividend"], "chart.line.uptrend.xyaxis"),
        (["工资", "薪", "奖金", "salary", "bonus"], "banknote.fill"),
        (["兼职", "副业", "工作", "work"], "briefcase.fill"),
        (["日用", "百货", "daily"], "basket.fill"),
        (["购物", "网购", "shopping"], "bag.fill"),
    ]

    static func suggestion(for name: String) -> String? {
        let name = name.lowercased()
        guard !name.isEmpty else { return nil }
        return words.first { entry in entry.0.contains { matches($0, in: name) } }?.1
    }

    /// Chinese matches anywhere; an English word only as a word, or
    /// the start of one when it is long: "team" is not tea.
    private static func matches(_ word: String, in name: String) -> Bool {
        guard word.first?.isASCII == true else { return name.contains(word) }
        return name.split { !$0.isLetter }.contains {
            word.count > 4 ? $0.hasPrefix(word) : $0 == word || $0 == word + "s"
        }
    }
}
