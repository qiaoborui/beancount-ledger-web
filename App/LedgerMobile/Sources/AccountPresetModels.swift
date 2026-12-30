import Foundation

/// 账户大类
public enum AccountTypeCategory: String, CaseIterable, Identifiable, Sendable {
    case bank = "bank"
    case wallet = "wallet"
    case credit = "credit"
    case cash = "cash"
    case wealth = "wealth"
    case loan = "loan"
    case receivable = "receivable"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bank: String(localized: "银行储蓄卡")
        case .wallet: String(localized: "电子钱包")
        case .credit: String(localized: "信用卡/信用额度")
        case .cash: String(localized: "现金账户")
        case .wealth: String(localized: "投资理财")
        case .loan: String(localized: "贷款/借款")
        case .receivable: String(localized: "应收款项")
        }
    }

    public var rootPrefix: String {
        switch self {
        case .bank: "Assets:Bank"
        case .wallet: "Assets:Wallet"
        case .credit: "Liabilities:CreditCard"
        case .cash: "Assets:Cash"
        case .wealth: "Assets:Investment"
        case .loan: "Liabilities:Loan"
        case .receivable: "Assets:Receivable"
        }
    }

    public var defaultIcon: String {
        switch self {
        case .bank: "building.columns"
        case .wallet: "iphone"
        case .credit: "creditcard"
        case .cash: "banknote"
        case .wealth: "chart.line.uptrend.xyaxis"
        case .loan: "percent"
        case .receivable: "arrow.uturn.backward"
        }
    }

    public var isLiability: Bool {
        self == .credit || self == .loan
    }
}

/// 机构分组
public enum InstitutionGroup: String, CaseIterable, Identifiable, Sendable {
    case national = "national"
    case commercial = "commercial"
    case digital = "digital"
    case credit = "credit"
    case crossBorder = "crossBorder"
    case wealthAndOther = "wealthAndOther"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .national: String(localized: "国有商业银行")
        case .commercial: String(localized: "头部股份制银行")
        case .digital: String(localized: "移动支付与电子钱包")
        case .credit: String(localized: "信用卡与消费信贷")
        case .crossBorder: String(localized: "港澳及海外银行")
        case .wealthAndOther: String(localized: "投资理财与现金")
        }
    }
}

/// 预设机构/账户项
public struct AccountPresetItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let category: AccountTypeCategory
    public let group: InstitutionGroup
    public let code: String
    public let icon: String
    public let suggestedCurrency: String?

    public init(
        id: String,
        name: String,
        category: AccountTypeCategory,
        group: InstitutionGroup = .commercial,
        code: String,
        icon: String,
        suggestedCurrency: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.group = group
        self.code = code
        self.icon = icon
        self.suggestedCurrency = suggestedCurrency
    }

    public var defaultAccount: String {
        "\(category.rootPrefix):\(code)"
    }
}

/// 常用中国本土账户预设列表
public enum AccountPresets {
    public static let commonCurrencies = ["CNY", "USD", "HKD", "JPY", "EUR", "GBP", "AUD", "CAD", "SGD"]

    public static let presets: [AccountPresetItem] = [
        // ── 国有商业银行 ──
        AccountPresetItem(id: "bank_icbc", name: String(localized: "中国工商银行"), category: .bank, group: .national, code: "ICBC", icon: "building.columns"),
        AccountPresetItem(id: "bank_ccb", name: String(localized: "中国建设银行"), category: .bank, group: .national, code: "CCB", icon: "building.columns"),
        AccountPresetItem(id: "bank_boc", name: String(localized: "中国银行"), category: .bank, group: .national, code: "BOC", icon: "building.columns"),
        AccountPresetItem(id: "bank_abc", name: String(localized: "中国农业银行"), category: .bank, group: .national, code: "ABC", icon: "building.columns"),
        AccountPresetItem(id: "bank_comm", name: String(localized: "交通银行"), category: .bank, group: .national, code: "COMM", icon: "building.columns"),
        AccountPresetItem(id: "bank_psbc", name: String(localized: "中国邮政储蓄银行"), category: .bank, group: .national, code: "PSBC", icon: "building.columns"),

        // ── 股份制商业银行 ──
        AccountPresetItem(id: "bank_cmb", name: String(localized: "招商银行"), category: .bank, group: .commercial, code: "CMB", icon: "building.columns"),
        AccountPresetItem(id: "bank_spdb", name: String(localized: "浦发银行"), category: .bank, group: .commercial, code: "SPDB", icon: "building.columns"),
        AccountPresetItem(id: "bank_citic", name: String(localized: "中信银行"), category: .bank, group: .commercial, code: "CITIC", icon: "building.columns"),
        AccountPresetItem(id: "bank_cmbc", name: String(localized: "中国民生银行"), category: .bank, group: .commercial, code: "CMBC", icon: "building.columns"),
        AccountPresetItem(id: "bank_cib", name: String(localized: "兴业银行"), category: .bank, group: .commercial, code: "CIB", icon: "building.columns"),
        AccountPresetItem(id: "bank_pab", name: String(localized: "平安银行"), category: .bank, group: .commercial, code: "PAB", icon: "building.columns"),
        AccountPresetItem(id: "bank_cgb", name: String(localized: "广发银行"), category: .bank, group: .commercial, code: "CGB", icon: "building.columns"),
        AccountPresetItem(id: "bank_ceb", name: String(localized: "中国光大银行"), category: .bank, group: .commercial, code: "CEB", icon: "building.columns"),
        AccountPresetItem(id: "bank_hxb", name: String(localized: "华夏银行"), category: .bank, group: .commercial, code: "HXB", icon: "building.columns"),
        AccountPresetItem(id: "bank_bob", name: String(localized: "北京银行"), category: .bank, group: .commercial, code: "BOB", icon: "building.columns"),
        AccountPresetItem(id: "bank_bos", name: String(localized: "上海银行"), category: .bank, group: .commercial, code: "BOS", icon: "building.columns"),
        AccountPresetItem(id: "bank_nbcb", name: String(localized: "宁波银行"), category: .bank, group: .commercial, code: "NBCB", icon: "building.columns"),

        // ── 港澳及海外银行 ──
        AccountPresetItem(id: "bank_cmbhk", name: String(localized: "招商永隆银行(香港)"), category: .bank, group: .crossBorder, code: "CMBHK", icon: "building.columns", suggestedCurrency: "HKD"),
        AccountPresetItem(id: "bank_hsbc", name: String(localized: "汇丰银行(HSBC)"), category: .bank, group: .crossBorder, code: "HSBC", icon: "building.columns", suggestedCurrency: "HKD"),
        AccountPresetItem(id: "bank_scb", name: String(localized: "渣打银行(Standard Chartered)"), category: .bank, group: .crossBorder, code: "SCB", icon: "building.columns", suggestedCurrency: "HKD"),
        AccountPresetItem(id: "bank_bochk", name: String(localized: "中银香港(BOCHK)"), category: .bank, group: .crossBorder, code: "BOCHK", icon: "building.columns", suggestedCurrency: "HKD"),
        AccountPresetItem(id: "bank_dbs", name: String(localized: "星展银行(DBS/POSB)"), category: .bank, group: .crossBorder, code: "DBS", icon: "building.columns", suggestedCurrency: "SGD"),
        AccountPresetItem(id: "bank_ocbc", name: String(localized: "华侨银行(OCBC)"), category: .bank, group: .crossBorder, code: "OCBC", icon: "building.columns", suggestedCurrency: "SGD"),
        AccountPresetItem(id: "bank_uob", name: String(localized: "大华银行(UOB)"), category: .bank, group: .crossBorder, code: "UOB", icon: "building.columns", suggestedCurrency: "SGD"),
        AccountPresetItem(id: "bank_wise", name: "Wise", category: .bank, group: .crossBorder, code: "Wise", icon: "globe", suggestedCurrency: "USD"),

        // ── 移动支付与电子钱包 ──
        AccountPresetItem(id: "wallet_wechat", name: String(localized: "微信零钱"), category: .wallet, group: .digital, code: "WeChat:LingQian", icon: "message.fill"),
        AccountPresetItem(id: "wallet_wechat_lqt", name: String(localized: "微信零钱通"), category: .wallet, group: .digital, code: "WeChat:LingQianTong", icon: "arrow.triangle.swap"),
        AccountPresetItem(id: "wallet_alipay", name: String(localized: "支付宝余额"), category: .wallet, group: .digital, code: "Alipay:Balance", icon: "creditcard.and.123"),
        AccountPresetItem(id: "wallet_alipay_yeb", name: String(localized: "支付宝余额宝"), category: .wallet, group: .digital, code: "Alipay:YuEBao", icon: "chart.line.uptrend.xyaxis"),
        AccountPresetItem(id: "wallet_unionpay", name: String(localized: "云闪付"), category: .wallet, group: .digital, code: "UnionPay", icon: "creditcard"),
        AccountPresetItem(id: "wallet_apple_cash", name: "Apple Cash", category: .wallet, group: .digital, code: "AppleCash", icon: "applelogo", suggestedCurrency: "USD"),
        AccountPresetItem(id: "wallet_paypal", name: "PayPal", category: .wallet, group: .digital, code: "PayPal", icon: "globe", suggestedCurrency: "USD"),
        AccountPresetItem(id: "wallet_grabpay", name: "GrabPay", category: .wallet, group: .digital, code: "GrabPay", icon: "car.fill", suggestedCurrency: "SGD"),
        AccountPresetItem(id: "wallet_octopus", name: String(localized: "八达通(Octopus)"), category: .wallet, group: .digital, code: "Octopus", icon: "wave.3.forward", suggestedCurrency: "HKD"),

        // ── 信用卡与消费分期 ──
        AccountPresetItem(id: "credit_cmb", name: String(localized: "招行信用卡"), category: .credit, group: .credit, code: "CMB", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_icbc", name: String(localized: "工行信用卡"), category: .credit, group: .credit, code: "ICBC", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_ccb", name: String(localized: "建行信用卡"), category: .credit, group: .credit, code: "CCB", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_boc", name: String(localized: "中行信用卡"), category: .credit, group: .credit, code: "BOC", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_comm", name: String(localized: "交行信用卡"), category: .credit, group: .credit, code: "COMM", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_cgb", name: String(localized: "广发信用卡"), category: .credit, group: .credit, code: "CGB", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_spdb", name: String(localized: "浦发信用卡"), category: .credit, group: .credit, code: "SPDB", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_citic", name: String(localized: "中信信用卡"), category: .credit, group: .credit, code: "CITIC", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_pab", name: String(localized: "平安信用卡"), category: .credit, group: .credit, code: "PAB", icon: "creditcard.fill"),
        AccountPresetItem(id: "credit_huabei", name: String(localized: "蚂蚁花呗"), category: .credit, group: .credit, code: "Huabei", icon: "hand.tap"),
        AccountPresetItem(id: "credit_baitiao", name: String(localized: "京东白条"), category: .credit, group: .credit, code: "Baitiao", icon: "cart.fill"),
        AccountPresetItem(id: "credit_meituan", name: String(localized: "美团月付"), category: .credit, group: .credit, code: "MeituanYuefu", icon: "fork.knife"),

        // ── 现金 ──
        AccountPresetItem(id: "cash_cny", name: String(localized: "人民币现金"), category: .cash, group: .wealthAndOther, code: "CNY", icon: "banknote"),
        AccountPresetItem(id: "cash_petty", name: String(localized: "备用零钱库"), category: .cash, group: .wealthAndOther, code: "PettyCash", icon: "tray.full"),

        // ── 投资理财 ──
        AccountPresetItem(id: "wealth_broker", name: String(localized: "A股证券账户"), category: .wealth, group: .wealthAndOther, code: "Brokerage", icon: "chart.xyaxis.line"),
        AccountPresetItem(id: "wealth_fund", name: String(localized: "公募基金账户"), category: .wealth, group: .wealthAndOther, code: "MutualFund", icon: "chart.pie.fill"),
        AccountPresetItem(id: "wealth_pension", name: String(localized: "个人养老金"), category: .wealth, group: .wealthAndOther, code: "Pension", icon: "umbrella.fill"),
        AccountPresetItem(id: "wealth_crypto", name: String(localized: "加密资产钱包"), category: .wealth, group: .wealthAndOther, code: "Crypto", icon: "bitcoinsign.circle", suggestedCurrency: "USD"),

        // ── 贷款 ──
        AccountPresetItem(id: "loan_mortgage", name: String(localized: "住房按揭贷款"), category: .loan, group: .wealthAndOther, code: "Mortgage", icon: "house.fill"),
        AccountPresetItem(id: "loan_personal", name: String(localized: "个人消费分期"), category: .loan, group: .wealthAndOther, code: "ConsumerLoan", icon: "percent"),

        // ── 应收 ──
        AccountPresetItem(id: "rec_lent", name: String(localized: "借出款项"), category: .receivable, group: .wealthAndOther, code: "Lent", icon: "person.line.dotted.person"),
        AccountPresetItem(id: "rec_deposit", name: String(localized: "押金/保证金"), category: .receivable, group: .wealthAndOther, code: "Deposit", icon: "lock.shield"),
        AccountPresetItem(id: "rec_reimbursement", name: String(localized: "公司代垫报销"), category: .receivable, group: .wealthAndOther, code: "Reimbursement", icon: "doc.text")
    ]

    public static func presets(for category: AccountTypeCategory) -> [AccountPresetItem] {
        presets.filter { $0.category == category }
    }

    public static func presets(for group: InstitutionGroup) -> [AccountPresetItem] {
        presets.filter { $0.group == group }
    }

    public static func search(query: String, category: AccountTypeCategory? = nil) -> [AccountPresetItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = category == nil ? presets : presets.filter { $0.category == category }
        guard !q.isEmpty else { return pool }
        return pool.filter { item in
            item.name.lowercased().contains(q) ||
            item.code.lowercased().contains(q) ||
            item.id.lowercased().contains(q)
        }
    }
}

/// 收支分类大类与子类预设
public enum CategoryKind: String, CaseIterable, Identifiable, Sendable {
    case expense = "Expenses"
    case income = "Income"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .expense: String(localized: "支出分类")
        case .income: String(localized: "收入分类")
        }
    }
}

public struct CategorySectionPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let code: String
    public let kind: CategoryKind
    public let icon: String
    public let items: [CategoryItemPreset]

    public var rootAccount: String {
        "\(kind.rawValue):\(code)"
    }
}

public struct CategoryItemPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let code: String
    public let icon: String

    public init(id: String, name: String, code: String, icon: String) {
        self.id = id
        self.name = name
        self.code = code
        self.icon = icon
    }
}

public enum CategoryPresets {
    public static let sections: [CategorySectionPreset] = [
        // ── 支出分类 (Expenses) ──
        CategorySectionPreset(id: "exp_food", name: String(localized: "餐饮美食"), code: "Food", kind: .expense, icon: "fork.knife", items: [
            CategoryItemPreset(id: "food_dining", name: String(localized: "堂食餐饮"), code: "Dining", icon: "fork.knife"),
            CategoryItemPreset(id: "food_takeaway", name: String(localized: "外卖订餐"), code: "Takeaway", icon: "takeoutbag.and.cup.and.straw"),
            CategoryItemPreset(id: "food_groceries", name: String(localized: "买菜生鲜"), code: "Groceries", icon: "carrot.fill"),
            CategoryItemPreset(id: "food_coffee", name: String(localized: "咖啡奶茶"), code: "Coffee", icon: "cup.and.saucer.fill"),
            CategoryItemPreset(id: "food_snacks", name: String(localized: "水果零食"), code: "Snacks", icon: "birthday.cake.fill")
        ]),
        CategorySectionPreset(id: "exp_daily", name: String(localized: "日用百货"), code: "Shopping", kind: .expense, icon: "bag.fill", items: [
            CategoryItemPreset(id: "shop_daily", name: String(localized: "日用百货"), code: "DailyGoods", icon: "basket.fill"),
            CategoryItemPreset(id: "shop_digital", name: String(localized: "数码科技"), code: "Electronics", icon: "laptopcomputer"),
            CategoryItemPreset(id: "shop_appliances", name: String(localized: "家用电器"), code: "Appliances", icon: "washer.fill"),
            CategoryItemPreset(id: "shop_supplies", name: String(localized: "办公文具"), code: "Supplies", icon: "paperclip")
        ]),
        CategorySectionPreset(id: "exp_transport", name: String(localized: "交通出行"), code: "Transport", kind: .expense, icon: "car.fill", items: [
            CategoryItemPreset(id: "trans_public", name: String(localized: "公交地铁"), code: "Public", icon: "tram.fill"),
            CategoryItemPreset(id: "trans_taxi", name: String(localized: "出租网约"), code: "Taxi", icon: "car.side.fill"),
            CategoryItemPreset(id: "trans_fuel", name: String(localized: "加油充电"), code: "Fuel", icon: "fuelpump.fill"),
            CategoryItemPreset(id: "trans_parking", name: String(localized: "停车过路"), code: "Parking", icon: "parkingsign"),
            CategoryItemPreset(id: "trans_flight", name: String(localized: "机票火车"), code: "Travel", icon: "airplane")
        ]),
        CategorySectionPreset(id: "exp_apparel", name: String(localized: "服饰装扮"), code: "Apparel", kind: .expense, icon: "tshirt.fill", items: [
            CategoryItemPreset(id: "apparel_clothes", name: String(localized: "衣服鞋包"), code: "Clothing", icon: "tshirt.fill"),
            CategoryItemPreset(id: "apparel_beauty", name: String(localized: "美妆护肤"), code: "Beauty", icon: "sparkles"),
            CategoryItemPreset(id: "apparel_hair", name: String(localized: "理发美甲"), code: "PersonalCare", icon: "scissors"),
            CategoryItemPreset(id: "apparel_accessories", name: String(localized: "首饰配饰"), code: "Accessories", icon: "crown.fill")
        ]),
        CategorySectionPreset(id: "exp_home", name: String(localized: "居家生活"), code: "Home", kind: .expense, icon: "house.fill", items: [
            CategoryItemPreset(id: "home_rent", name: String(localized: "房屋租金"), code: "Rent", icon: "house"),
            CategoryItemPreset(id: "home_utilities", name: String(localized: "水电燃气"), code: "Utilities", icon: "bolt.fill"),
            CategoryItemPreset(id: "home_telecom", name: String(localized: "宽带话费"), code: "Telecom", icon: "antenna.radiowaves.left.and.right"),
            CategoryItemPreset(id: "home_property", name: String(localized: "物业维修"), code: "Maintenance", icon: "wrench.and.screwdriver.fill")
        ]),
        CategorySectionPreset(id: "exp_fun", name: String(localized: "休闲娱乐"), code: "Entertainment", kind: .expense, icon: "gamecontroller.fill", items: [
            CategoryItemPreset(id: "fun_leisure", name: String(localized: "休闲玩乐"), code: "Leisure", icon: "film.fill"),
            CategoryItemPreset(id: "fun_games", name: String(localized: "游戏消费"), code: "Games", icon: "gamecontroller"),
            CategoryItemPreset(id: "fun_subs", name: String(localized: "影音会员"), code: "Subscriptions", icon: "play.rectangle.fill"),
            CategoryItemPreset(id: "fun_travel", name: String(localized: "旅游度假"), code: "Tourism", icon: "map.fill")
        ]),
        CategorySectionPreset(id: "exp_health", name: String(localized: "医疗健康"), code: "Health", kind: .expense, icon: "cross.case.fill", items: [
            CategoryItemPreset(id: "health_med", name: String(localized: "药品门诊"), code: "Medical", icon: "pills.fill"),
            CategoryItemPreset(id: "health_checkup", name: String(localized: "体检保健"), code: "Checkup", icon: "heart.text.square.fill"),
            CategoryItemPreset(id: "health_dental", name: String(localized: "牙科眼科"), code: "Dental", icon: "staroflife.fill")
        ]),
        CategorySectionPreset(id: "exp_fitness", name: String(localized: "运动健身"), code: "Fitness", kind: .expense, icon: "figure.run", items: [
            CategoryItemPreset(id: "fit_gym", name: String(localized: "健身私教"), code: "Gym", icon: "figure.run"),
            CategoryItemPreset(id: "fit_gear", name: String(localized: "运动装备"), code: "Gear", icon: "sportscourt.fill"),
            CategoryItemPreset(id: "fit_tickets", name: String(localized: "场馆门票"), code: "Venues", icon: "ticket.fill")
        ]),
        CategorySectionPreset(id: "exp_edu", name: String(localized: "学习提升"), code: "Education", kind: .expense, icon: "book.fill", items: [
            CategoryItemPreset(id: "edu_books", name: String(localized: "书籍读物"), code: "Books", icon: "book.fill"),
            CategoryItemPreset(id: "edu_courses", name: String(localized: "培训课程"), code: "Courses", icon: "graduationcap.fill"),
            CategoryItemPreset(id: "edu_software", name: String(localized: "效率软件"), code: "Software", icon: "macbook.and.iphone")
        ]),
        CategorySectionPreset(id: "exp_social", name: String(localized: "人情社交"), code: "Social", kind: .expense, icon: "person.2.fill", items: [
            CategoryItemPreset(id: "soc_gift", name: String(localized: "礼金红包"), code: "Gifts", icon: "gift.fill"),
            CategoryItemPreset(id: "soc_treat", name: String(localized: "聚会请客"), code: "Treats", icon: "wineglass.fill"),
            CategoryItemPreset(id: "soc_parents", name: String(localized: "孝敬长辈"), code: "Family", icon: "heart.fill")
        ]),
        CategorySectionPreset(id: "exp_pets", name: String(localized: "宠物宝贝"), code: "Pets", kind: .expense, icon: "pawprint.fill", items: [
            CategoryItemPreset(id: "pets_food", name: String(localized: "宠物主粮"), code: "Food", icon: "pawprint.fill"),
            CategoryItemPreset(id: "pets_medical", name: String(localized: "宠物医疗"), code: "Medical", icon: "cross.case"),
            CategoryItemPreset(id: "pets_supplies", name: String(localized: "宠物用品"), code: "Supplies", icon: "basket")
        ]),
        CategorySectionPreset(id: "exp_car", name: String(localized: "养车用车"), code: "Vehicle", kind: .expense, icon: "car.side.fill", items: [
            CategoryItemPreset(id: "car_maintenance", name: String(localized: "保养维修"), code: "Maintenance", icon: "car.badge.gearshape.fill"),
            CategoryItemPreset(id: "car_insurance", name: String(localized: "车辆保险"), code: "Insurance", icon: "shield.fill"),
            CategoryItemPreset(id: "car_wash", name: String(localized: "洗车美容"), code: "Wash", icon: "drop.fill")
        ]),
        CategorySectionPreset(id: "exp_finance", name: String(localized: "金融支出"), code: "Finance", kind: .expense, icon: "creditcard.trianglebadge.exclamationmark", items: [
            CategoryItemPreset(id: "fin_interest", name: String(localized: "利息支出"), code: "Interest", icon: "percent"),
            CategoryItemPreset(id: "fin_fees", name: String(localized: "手续费杂费"), code: "Fees", icon: "doc.plaintext")
        ]),
        CategorySectionPreset(id: "exp_other", name: String(localized: "其他支出"), code: "Other", kind: .expense, icon: "ellipsis.circle.fill", items: [
            CategoryItemPreset(id: "other_misc", name: String(localized: "杂项支出"), code: "Misc", icon: "questionmark.circle"),
            CategoryItemPreset(id: "other_loss", name: String(localized: "意外丢失"), code: "Loss", icon: "exclamationmark.triangle.fill")
        ]),

        // ── 收入分类 (Income) ──
        CategorySectionPreset(id: "inc_career", name: String(localized: "职业薪酬"), code: "Career", kind: .income, icon: "briefcase.fill", items: [
            CategoryItemPreset(id: "career_salary", name: String(localized: "工资薪金"), code: "Salary", icon: "banknote.fill"),
            CategoryItemPreset(id: "career_bonus", name: String(localized: "年终奖金"), code: "Bonus", icon: "dollarsign.circle.fill"),
            CategoryItemPreset(id: "career_allowance", name: String(localized: "补贴加班"), code: "Allowance", icon: "clock.fill")
        ]),
        CategorySectionPreset(id: "inc_freelance", name: String(localized: "副业兼职"), code: "Freelance", kind: .income, icon: "laptopcomputer.and.ipad", items: [
            CategoryItemPreset(id: "freelance_gig", name: String(localized: "兼职外快"), code: "Gig", icon: "briefcase.fill"),
            CategoryItemPreset(id: "freelance_service", name: String(localized: "劳务咨询"), code: "Consulting", icon: "person.crop.artframe"),
            CategoryItemPreset(id: "freelance_content", name: String(localized: "内容创作"), code: "Content", icon: "pencil.and.outline")
        ]),
        CategorySectionPreset(id: "inc_invest", name: String(localized: "资本理财"), code: "Investment", kind: .income, icon: "chart.line.uptrend.xyaxis", items: [
            CategoryItemPreset(id: "invest_interest", name: String(localized: "存款利息"), code: "Interest", icon: "percent"),
            CategoryItemPreset(id: "invest_dividend", name: String(localized: "股息分红"), code: "Dividends", icon: "chart.pie.fill"),
            CategoryItemPreset(id: "invest_gains", name: String(localized: "理财收益"), code: "CapitalGains", icon: "chart.line.uptrend.xyaxis")
        ]),
        CategorySectionPreset(id: "inc_rental", name: String(localized: "资产出租"), code: "Rental", kind: .income, icon: "house.fill", items: [
            CategoryItemPreset(id: "rental_house", name: String(localized: "房屋租金"), code: "House", icon: "house.fill"),
            CategoryItemPreset(id: "rental_parking", name: String(localized: "车位租金"), code: "Parking", icon: "parkingsign")
        ]),
        CategorySectionPreset(id: "inc_gifts", name: String(localized: "人情礼金"), code: "Gifts", kind: .income, icon: "gift.fill", items: [
            CategoryItemPreset(id: "gifts_redpacket", name: String(localized: "亲友红包"), code: "RedPacket", icon: "envelope.fill"),
            CategoryItemPreset(id: "gifts_holiday", name: String(localized: "节日馈赠"), code: "Holiday", icon: "gift.fill")
        ]),
        CategorySectionPreset(id: "inc_refund", name: String(localized: "退款返还"), code: "Refund", kind: .income, icon: "arrow.counterclockwise", items: [
            CategoryItemPreset(id: "refund_reimburse", name: String(localized: "差旅报销"), code: "Reimbursement", icon: "doc.text.fill"),
            CategoryItemPreset(id: "refund_shop", name: String(localized: "购物退款"), code: "Shopping", icon: "arrow.uturn.backward"),
            CategoryItemPreset(id: "refund_tax", name: String(localized: "退税补贴"), code: "TaxAndGrants", icon: "arrow.counterclockwise")
        ]),
        CategorySectionPreset(id: "inc_other", name: String(localized: "其他收入"), code: "Other", kind: .income, icon: "plus.circle.fill", items: [
            CategoryItemPreset(id: "other_secondhand", name: String(localized: "二手闲置"), code: "SecondHand", icon: "arrow.2.squarepath"),
            CategoryItemPreset(id: "other_windfall", name: String(localized: "意外所得"), code: "Windfall", icon: "sparkles")
        ])
    ]

    public static func sections(for kind: CategoryKind) -> [CategorySectionPreset] {
        sections.filter { $0.kind == kind }
    }
}

/// Beancount 账户命名与拼音生成引擎
public enum BeancountNaming {
    private static let knownAliasList: [(key: String, code: String)] = [
        ("招商银行", "CMB"), ("工商银行", "ICBC"), ("建设银行", "CCB"), ("中国银行", "BOC"),
        ("农业银行", "ABC"), ("交通银行", "COMM"), ("浦发银行", "SPDB"), ("中信银行", "CITIC"),
        ("民生银行", "CMBC"), ("兴业银行", "CIB"), ("平安银行", "PAB"), ("邮政储蓄", "PSBC"),
        ("广发银行", "CGB"), ("光大银行", "CEB"), ("华夏银行", "HXB"), ("北京银行", "BOB"),
        ("上海银行", "BOS"), ("宁波银行", "NBCB"), ("招商永隆", "CMBHK"), ("汇丰银行", "HSBC"),
        ("微信零钱通", "WeChat:LingQianTong"), ("微信零钱", "WeChat:LingQian"),
        ("支付宝余额宝", "Alipay:YuEBao"), ("支付宝余额", "Alipay:Balance"),
        ("京东白条", "Baitiao"), ("美团月付", "MeituanYuefu"),
        ("招商", "CMB"), ("招行", "CMB"), ("工商", "ICBC"), ("工行", "ICBC"),
        ("建设", "CCB"), ("建行", "CCB"), ("中行", "BOC"), ("农行", "ABC"), ("交行", "COMM"),
        ("微信", "WeChat"), ("支付宝", "Alipay"), ("余额宝", "YuEBao"), ("花呗", "Huabei"),
        ("白条", "Baitiao"), ("现金", "Cash"), ("餐饮", "Food"), ("外卖", "Takeaway"),
        ("咖啡", "Coffee"), ("买菜", "Groceries"), ("房租", "Rent"), ("水电", "Utilities"),
        ("交通", "Transport"), ("打车", "Taxi"), ("地铁", "Subway"), ("公交", "Bus"),
        ("工资", "Salary"), ("奖金", "Bonus"), ("宠物", "Pets"), ("养车", "Vehicle"),
        ("保险", "Insurance"), ("健身", "Fitness"), ("服饰", "Clothing"), ("美妆", "Beauty"),
        ("娱乐", "Entertainment"), ("医疗", "Health"), ("学习", "Education"), ("报销", "Reimbursement"),
        ("兼职", "Freelance"), ("利息", "Interest"), ("分红", "Dividends")
    ]

    /// 将中文转换为大驼峰拼音，同时保留常见金融机构与消费词的英文/代码映射
    public static func toPinyinCamelCase(_ text: String) -> String {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return "" }

        // 1. 从长到短将已知关键词替换为标记（例如 [CMB]）
        var tokenMap: [String: String] = [:]
        var counter = 0
        for (keyword, code) in knownAliasList {
            if working.contains(keyword) {
                let token = "TOKEN\(counter)X"
                counter += 1
                tokenMap[token] = code
                working = working.replacingOccurrences(of: keyword, with: " \(token) ")
            }
        }

        // 2. 将字符串拆分为由空格分隔的段落
        let segments = working.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var resultSegments: [String] = []

        for seg in segments {
            if let mappedCode = tokenMap[seg] {
                resultSegments.append(mappedCode)
            } else {
                // 将中文段落转为拼音大驼峰
                let mutable = NSMutableString(string: seg) as CFMutableString
                CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
                CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)

                let words = (mutable as String)
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    .joined()

                if !words.isEmpty {
                    resultSegments.append(words)
                }
            }
        }

        let combined = resultSegments.joined(separator: ":")
        return combined.isEmpty ? "Custom" : combined
    }

    /// 构造建议的完整账户路径
    public static func buildAccountPath(
        category: AccountTypeCategory,
        preset: AccountPresetItem?,
        customName: String,
        detail: String? = nil
    ) -> String {
        let baseAccount: String
        if let preset {
            baseAccount = preset.defaultAccount
        } else {
            let segment = toPinyinCamelCase(customName)
            baseAccount = "\(category.rootPrefix):\(segment.isEmpty ? "Custom" : segment)"
        }

        let detailTrimmed = (detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !detailTrimmed.isEmpty {
            let detailSegment = toPinyinCamelCase(detailTrimmed)
            if !detailSegment.isEmpty {
                return "\(baseAccount):\(detailSegment)"
            }
        }
        return baseAccount
    }

    /// 构造建议的分类账户路径
    public static func buildCategoryPath(
        kind: CategoryKind,
        sectionCode: String,
        itemCode: String?,
        customName: String
    ) -> String {
        let root = kind.rawValue
        if let itemCode, !itemCode.isEmpty {
            return "\(root):\(sectionCode):\(itemCode)"
        }
        let pinyin = toPinyinCamelCase(customName)
        let sub = pinyin.isEmpty ? "Custom" : pinyin
        return "\(root):\(sectionCode):\(sub)"
    }

    /// 校验是否是合法的 Beancount 账户名
    public static func isValidAccountPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }

        let roots = ["Assets", "Liabilities", "Equity", "Income", "Expenses"]
        guard roots.contains(String(parts[0])) else { return false }

        let segmentRegex = try? NSRegularExpression(pattern: "^[A-Z0-9][A-Za-z0-9-]*$")
        for part in parts.dropFirst() {
            let str = String(part)
            let range = NSRange(location: 0, length: str.utf16.count)
            guard segmentRegex?.firstMatch(in: str, options: [], range: range) != nil else {
                return false
            }
        }
        return true
    }
}

/// An account at any institution the person names, with no built-in preset
/// behind it: the path is `<type root>:<institution code>[:<detail>]` and the
/// alias carries the names, so the account lives in the ledger itself.
public struct CustomAccountSpec: Equatable, Sendable {
    public var category: AccountTypeCategory
    /// The institution's name as the person calls it (任意银行、钱包、券商).
    public var institution: String
    /// Card tail, purpose or sub-account; optional.
    public var detail: String
    /// The institution's account code (`Chase`, `DemoBank`, `Bank:Sub`);
    /// empty derives it from the name.
    public var code: String

    public init(category: AccountTypeCategory, institution: String, detail: String = "", code: String = "") {
        self.category = category
        self.institution = institution
        self.detail = detail
        self.code = code
    }

    /// `code` cleaned to Beancount components: letters, digits and dashes,
    /// each starting with a capital or digit.
    public var institutionCode: String {
        let components = code.split(separator: ":").map { part -> String in
            let kept = part.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            guard let head = kept.first else { return "" }
            return head.uppercased() + kept.dropFirst()
        }.filter { !$0.isEmpty && $0.first != "-" }
        if !components.isEmpty { return components.joined(separator: ":") }
        let name = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "" : BeancountNaming.toPinyinCamelCase(name)
    }

    public var accountPath: String {
        let base = "\(category.rootPrefix):\(institutionCode.isEmpty ? "Custom" : institutionCode)"
        let note = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let segment = note.isEmpty ? "" : BeancountNaming.toPinyinCamelCase(note)
        return segment.isEmpty ? base : "\(base):\(segment)"
    }

    public var alias: String {
        let name = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? name : "\(name) (\(note))"
    }

    public var isValid: Bool {
        !institution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && BeancountNaming.isValidAccountPath(accountPath)
    }
}

/// 创建账户请求模型
public struct LedgerAccountInput: Codable, Equatable, Sendable {
    public let date: String
    public let account: String
    public let alias: String
    public let currency: String

    public init(date: String, account: String, alias: String, currency: String) {
        self.date = date
        self.account = account
        self.alias = alias
        self.currency = currency
    }
}

/// A change to an account the ledger already has (`accounts/operations`).
struct LedgerAccountOperation: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Writes `alias`, `icon` and `hidden` under the account's `open`.
        case update
        /// Closes the account from `date`.
        case disable
        /// Takes the account's `close` out again.
        case enable
    }

    let kind: Kind
    let date: String
    let account: String
    var alias: String? = nil
    var icon: String? = nil
    /// Nil leaves it as it is.
    var hidden: Bool? = nil
}

struct LedgerAccountOperationsRequest: Codable, Sendable {
    let operations: [LedgerAccountOperation]
}

/// The import configurations a new ledger starts with. Every account they
/// name is one the ledger opens: a rule whose account the ledger lacks is
/// left out, and a category it lacks falls back to 其他支出.
public enum LedgerImportTemplates {
    /// The catch-all categories every configuration falls back to; a new
    /// ledger opens both.
    public static let otherExpense = "Expenses:Other"
    public static let otherIncome = "Income:Other"
    /// What no rule matches stays undecided: the import suggests a category
    /// from the ledger's history and the bill, or asks.
    static let undecidedExpense = "Expenses:Unknown"
    static let undecidedIncome = "Income:Unknown"

    public struct Account: Equatable, Sendable {
        public let account: String
        public let currency: String
        /// What the person calls the account; names the bank in a rule.
        public let name: String
        /// The last four digits of a card, as a bill writes them.
        public let tail: String
        /// The wallets the card is linked to; nil means not asked.
        public let payVia: [String]?
        public init(account: String, currency: String, name: String = "", tail: String = "", payVia: [String]? = nil) {
            self.account = account
            self.currency = currency
            self.name = name
            self.tail = tail
            self.payVia = payVia
        }

        /// A card a wallet can be linked to, and whether it is a credit card.
        var isCard: Bool { isDebitCard || isCreditCard }
        var isDebitCard: Bool { account.hasPrefix("Assets:Bank") || account.hasPrefix("Assets:Savings") }
        var isCreditCard: Bool { account.hasPrefix("Liabilities:CreditCard") }
    }

    /// One rule per card linked to a wallet, so a bill's payment method lands
    /// on the right account. A card with a tail is matched by it (`(1234)`
    /// appears in both Alipay's and WeChat's wording), the rest by the bank's
    /// name and kind. The most specific rules come first, because the first
    /// rule that matches wins. nil when the person was never asked, which
    /// keeps the older "first card of each kind" rules.
    static func cardRules(wallet: String, accounts: [Account]) -> [(method: String, account: String)]? {
        let cards = accounts.filter(\.isCard)
        guard cards.contains(where: { $0.payVia != nil }) else { return nil }
        let linked = cards.filter { $0.payVia?.contains(wallet) == true }
        var tailed: [(method: String, account: String)] = []
        var credit: [(method: String, account: String)] = []
        var debit: [(method: String, account: String)] = []
        for card in linked {
            if !card.tail.isEmpty {
                tailed.append(("(\(card.tail))", card.account))
            } else if let bank = billBank(card.name) {
                if card.isCreditCard {
                    credit.append(("\(bank)信用卡", card.account))
                } else {
                    debit.append((wallet == "wechat" ? "\(bank)(" : "\(bank)储蓄卡", card.account))
                }
            }
        }
        var rules = tailed + credit + debit
        // Whatever else a bill names falls to the first linked card of its kind.
        if let card = linked.first(where: \.isCreditCard) { rules.append(("信用卡", card.account)) }
        if let card = linked.first(where: \.isDebitCard) { rules.append(("储蓄卡", card.account)) }
        return rules
    }

    private static let bankAliases: [(short: String, full: String)] = [
        ("招行", "招商银行"), ("建行", "建设银行"), ("工行", "工商银行"), ("中行", "中国银行"), ("农行", "农业银行"),
        ("交行", "交通银行"), ("邮储", "邮政储蓄银行"), ("浦发", "浦发银行"), ("中信", "中信银行"), ("广发", "广发银行"),
        ("平安", "平安银行"), ("民生", "民生银行"), ("兴业", "兴业银行"), ("光大", "光大银行"), ("华夏", "华夏银行"),
    ]

    /// The bank's name as a bill writes it: 招行信用卡 → 招商银行, 中国建设银行 → 建设银行.
    static func billBank(_ name: String) -> String? {
        var text = name
        for word in ["信用卡", "储蓄卡", "借记卡", "卡"] { text = text.replacingOccurrences(of: word, with: "") }
        text = text.trimmingCharacters(in: .whitespaces)
        if let alias = bankAliases.first(where: { text.hasPrefix($0.short) && !text.contains("银行") }) { return alias.full }
        if text.hasPrefix("中国"), text != "中国银行", text.count > 4 { text.removeFirst(2) }
        return text.count >= 2 ? text : nil
    }

    /// The configuration files for the chosen channels (`manual` has none),
    /// from each channel's setup template in the import channel registry.
    /// No channel chosen means the registry's default setup channels.
    public static func configs(channels: [String], currency: String, accounts: [Account],
                               categories: [String]) -> [(path: String, content: String)] {
        configs(channels: channels, currency: currency, accounts: accounts, categories: categories,
                registry: .current)
    }

    static func configs(channels: [String], currency: String, accounts: [Account], categories: [String],
                        registry: LedgerImportChannelRegistry) -> [(path: String, content: String)] {
        let chosen = channels.isEmpty ? registry.defaultSetupChannelIDs
            : channels.filter { $0 != LedgerImportChannelRegistry.manual }
        let paths = accounts.map(\.account)
        func first(_ prefix: String, containing marks: [String] = []) -> Account? {
            let candidates = accounts.filter { $0.account.hasPrefix(prefix) }
            for mark in marks {
                if let hit = candidates.first(where: { $0.account.localizedCaseInsensitiveContains(mark) }) { return hit }
            }
            return marks.isEmpty ? candidates.first : nil
        }
        let bank = first("Assets:Bank")
        let credit = first("Liabilities:CreditCard")
        var files: [(path: String, content: String)] = []
        for id in chosen {
            guard let template = registry.enabledChannel(id)?.setup?.template else { continue }
            switch template.kind {
            case .alipay:
                files.append((template.path, generateAlipayConfig(
                    currency: currency, walletAccount: first("Assets:Wallet", containing: ["Alipay:Balance", "Alipay"])?.account,
                    bankAccount: bank?.account, creditAccount: credit?.account, categories: categories,
                    yuebaoAccount: paths.first { $0.contains("YuEBao") },
                    huabeiAccount: paths.first { $0.hasPrefix("Liabilities:") && $0.contains("Huabei") },
                    cardRules: cardRules(wallet: "alipay", accounts: accounts))))
            case .wechat:
                files.append((template.path, generateWechatConfig(
                    currency: currency, walletAccount: first("Assets:Wallet", containing: ["WeChat:LingQian", "WeChat"])?.account,
                    bankAccount: bank?.account, creditAccount: credit?.account, categories: categories,
                    lingqiantongAccount: paths.first { $0.contains("LingQianTong") },
                    cardRules: cardRules(wallet: "wechat", accounts: accounts))))
            case .statement:
                // An asset statement books money in as income; a card's
                // refunds go back against spending.
                let account = first(template.accountRoot, containing: template.accountMarks) ?? first(template.accountRoot)
                let isAsset = template.accountRoot.hasPrefix("Assets:")
                files.append((template.path, statementConfig(
                    title: template.title,
                    currency: account.map { $0.currency.isEmpty ? currency : $0.currency } ?? template.fallbackCurrency ?? currency,
                    cash: account?.account, minus: undecidedExpense, plus: isAsset ? undecidedIncome : undecidedExpense)))
            case .meituan:
                let account = first("Liabilities:", containing: ["Meituan"]) ?? first("Assets:Wallet") ?? bank
                files.append((template.path, meituanConfig(
                    currency: currency, cash: account?.account,
                    food: pick(categories, ["Expenses:Food:Takeaway", "Expenses:Food"]))))
            }
        }
        return files
    }

    /// The first category under any of the prefixes, in the ledger's order.
    static func pick(_ categories: [String], _ prefixes: [String]) -> String {
        for prefix in prefixes {
            if let hit = categories.first(where: { $0 == prefix || $0.hasPrefix(prefix + ":") }) { return hit }
        }
        return otherExpense
    }

    static func statementConfig(title: String, currency: String, cash: String?, minus: String, plus: String) -> String {
        var lines = [
            "defaultMinusAccount: \(minus)",
            "defaultPlusAccount: \(plus)",
        ]
        if let cash { lines.append("defaultCashAccount: \(cash)") }
        lines += ["defaultCurrency: \(currency)", "title: \(title)"]
        return lines.joined(separator: "\n") + "\n"
    }

    static func meituanConfig(currency: String, cash: String?, food: String) -> String {
        var lines = [
            "defaultMinusAccount: \(undecidedIncome)",
            "defaultPlusAccount: \(food)",
        ]
        if let cash { lines.append("defaultCashAccount: \(cash)") }
        lines += ["defaultCurrency: \(currency)", "title: 美团账单导入配置", "mt:", "  rules:"]
        if let cash { lines += ["    - methodAccount: \(cash)"] }
        // Orders paid with WeChat Pay or Alipay arrive with those bills.
        lines += ["    - method: 微信支付", "      ignore: true", "    - method: 支付宝", "      ignore: true"]
        return lines.joined(separator: "\n") + "\n"
    }

    public static func generateAlipayConfig(
        currency: String = "CNY",
        walletAccount: String? = nil,
        bankAccount: String? = nil,
        creditAccount: String? = nil,
        categories: [String] = [],
        yuebaoAccount: String? = nil,
        huabeiAccount: String? = nil,
        cardRules: [(method: String, account: String)]? = nil
    ) -> String {
        let food = pick(categories, ["Expenses:Food"])
        let shop = pick(categories, ["Expenses:Shopping"])
        let transport = pick(categories, ["Expenses:Transport"])
        let fun = pick(categories, ["Expenses:Entertainment"])
        let health = pick(categories, ["Expenses:Health"])
        let home = pick(categories, ["Expenses:Home"])
        var lines = [
            "defaultMinusAccount: \(undecidedIncome)",
            "defaultPlusAccount: \(undecidedExpense)",
        ]
        if let cash = walletAccount ?? bankAccount { lines.append("defaultCashAccount: \(cash)") }
        lines += ["defaultCurrency: \(currency)", "title: 支付宝账单导入配置", "alipay:", "  rules:"]
        func method(_ name: String, _ account: String?, fullMatch: Bool = false) {
            guard let account else { return }
            lines.append("    - method: \(name)")
            if fullMatch { lines.append("      fullMatch: true") }
            lines.append("      methodAccount: \(account)")
        }
        method("余额", walletAccount, fullMatch: true)
        method("余额宝", yuebaoAccount, fullMatch: true)
        method("花呗", huabeiAccount)
        if let cardRules {
            for rule in cardRules { method(rule.method, rule.account) }
        } else {
            method("信用卡", creditAccount)
            method("储蓄卡", bankAccount)
        }
        for (category, account) in [("餐饮美食", food), ("日用百货", shop), ("交通出行", transport), ("文化休闲", fun),
                                    ("医疗健康", health), ("生活服务", home)] {
            lines += ["    - category: \(category)", "      targetAccount: \(account)"]
        }
        for (peers, account) in [("外卖,美团,饿了么", food), ("咖啡,星巴克,瑞幸", food), ("超市,便利店,罗森,全家", shop),
                                 ("滴滴,打车,高德", transport), ("地铁,公交,乘车码", transport)] {
            lines += ["    - peer: \(peers)", "      targetAccount: \(account)"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func generateWechatConfig(
        currency: String = "CNY",
        walletAccount: String? = nil,
        bankAccount: String? = nil,
        creditAccount: String? = nil,
        categories: [String] = [],
        lingqiantongAccount: String? = nil,
        cardRules: [(method: String, account: String)]? = nil
    ) -> String {
        let food = pick(categories, ["Expenses:Food"])
        let shop = pick(categories, ["Expenses:Shopping"])
        let transport = pick(categories, ["Expenses:Transport"])
        let fun = pick(categories, ["Expenses:Entertainment"])
        let health = pick(categories, ["Expenses:Health"])
        let home = pick(categories, ["Expenses:Home"])
        var lines = [
            "defaultMinusAccount: \(undecidedIncome)",
            "defaultPlusAccount: \(undecidedExpense)",
        ]
        if let cash = walletAccount ?? bankAccount { lines.append("defaultCashAccount: \(cash)") }
        lines += ["defaultCurrency: \(currency)", "title: 微信支付账单导入配置", "wechat:", "  rules:"]
        func method(_ name: String, _ account: String?, fullMatch: Bool = false) {
            guard let account else { return }
            lines.append("    - method: \(name)")
            if fullMatch { lines.append("      fullMatch: true") }
            lines.append("      methodAccount: \(account)")
        }
        method("零钱", walletAccount, fullMatch: true)
        method("零钱通", lingqiantongAccount, fullMatch: true)
        if let cardRules {
            for rule in cardRules { method(rule.method, rule.account) }
        } else {
            method("信用卡", creditAccount)
            method("储蓄卡", bankAccount)
        }
        method("/", walletAccount)
        for (peers, account) in [("外卖,美团,饿了么", food), ("咖啡,星巴克,瑞幸", food), ("超市,便利店,生鲜,水果", shop),
                                 ("滴滴,打车,网约车", transport), ("地铁,公交,乘车码", transport), ("药房,医院,健康", health),
                                 ("酒店,客栈,民宿", fun), ("水电燃气,物业", home)] {
            lines += ["    - peer: \(peers)", "      targetAccount: \(account)"]
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
