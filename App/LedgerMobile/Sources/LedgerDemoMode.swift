import Foundation

/// 演示模式: a made-up ledger to show the App to someone without showing
/// one's own money. Entering it imports a fresh copy of
/// examples/demo-ledger (a year of invented entries, moved forward so the
/// newest falls on today) and seeds the assistant's history, artifacts and
/// memory beside it, so every page has something to show. The seeded numbers
/// are read from the moved entries, so they agree with the ledger's own pages.
///
/// The ledger lives in the catalog like any other but is named by its id in
/// the session's defaults; `LedgerSession` hides it outside 演示模式 and hides
/// every other ledger inside it.
enum LedgerDemoMode {
    static let folderName = "demo-ledger"

    /// The bundled ledger; nil in a build without it.
    static var bundled: URL? { Bundle.main.url(forResource: folderName, withExtension: nil) }

    /// A fresh copy of `source` moved forward to `today`.
    static func prepare(from source: URL, today: Date = Date()) throws -> URL {
        try LedgerSampleLedger.prepare(from: source, today: today)
    }

    /// Every .bean file's text under `folder`.
    static func ledgerTexts(in folder: URL) throws -> [String] {
        let manager = FileManager.default
        let files = (manager.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "bean" }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    // MARK: Seed

    /// What the assistant's runtime folder starts with.
    struct Seed {
        var conversations: [LedgerAgentSavedConversation]
        var artifacts: [LedgerAgentArtifactRecord]
        /// Memory file path → content.
        var memory: [String: String]
    }

    static func seed(ledgerTexts texts: [String], now: Date = Date(),
                     calendar: Calendar = .init(identifier: .gregorian)) -> Seed {
        let facts = Facts(texts)
        var builder = SeedBuilder(facts: facts, now: now, calendar: calendar)
        return builder.build()
    }

    /// Writes `seed` into the ledger's runtime folder.
    static func write(_ seed: Seed, to workspace: LocalLedgerWorkspace) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for conversation in seed.conversations {
            try await workspace.saveAgentConversation(id: conversation.id, data: encoder.encode(conversation))
        }
        for artifact in seed.artifacts {
            try await workspace.saveAgentArtifact(id: artifact.id, data: LedgerAgentArtifactRecord.encoder.encode(artifact))
        }
        for (path, text) in seed.memory.sorted(by: { $0.key < $1.key }) {
            try await workspace.saveAgentMemoryFile(path, text: text)
        }
    }

    // MARK: Facts

    /// One posting of a transaction, in CNY.
    struct Posting {
        let account: String
        let amount: Double
    }

    struct Transaction {
        let date: String
        let payee: String
        let narration: String
        let tags: [String]
        let postings: [Posting]

        var month: String { String(date.prefix(7)) }
    }

    /// Sums read from the ledger's text. The demo ledger is written by
    /// scripts/make-demo-ledger.py in one plain layout, which is all this
    /// reads: a dated `*` or `!` header line, then indented postings.
    struct Facts {
        let transactions: [Transaction]
        /// The newest transaction's date, yyyy-mm-dd.
        let today: String

        init(_ texts: [String]) {
            var transactions: [Transaction] = []
            for text in texts {
                var current: (date: String, payee: String, narration: String, tags: [String])?
                var postings: [Posting] = []
                func flush() {
                    if let current {
                        transactions.append(Transaction(date: current.date, payee: current.payee,
                                                        narration: current.narration, tags: current.tags,
                                                        postings: postings))
                    }
                    current = nil
                    postings = []
                }
                for line in text.components(separatedBy: "\n") {
                    if let header = Self.header(line) {
                        flush()
                        current = header
                    } else if current != nil, line.hasPrefix("  "), let posting = Self.posting(line) {
                        postings.append(posting)
                    } else if !line.hasPrefix("  ") {
                        flush()
                    }
                }
                flush()
            }
            transactions.sort { $0.date < $1.date }
            self.transactions = transactions
            today = transactions.last?.date ?? "1970-01-01"
        }

        private static func header(_ line: String) -> (date: String, payee: String, narration: String, tags: [String])? {
            guard line.count > 13, line.prefix(4).allSatisfy(\.isNumber) else { return nil }
            let chars = Array(line)
            guard chars[10] == " ", chars[11] == "*" || chars[11] == "!" else { return nil }
            let quoted = line.components(separatedBy: "\"")
            guard quoted.count >= 5 else { return nil }
            let tags = quoted[4].split(separator: " ").filter { $0.hasPrefix("#") }.map { String($0.dropFirst()) }
            return (String(line.prefix(10)), quoted[1], quoted[3], tags)
        }

        private static func posting(_ line: String) -> Posting? {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3, parts[2] == "CNY", let amount = Double(parts[1]) else { return nil }
            return Posting(account: String(parts[0]), amount: amount)
        }

        /// The months with entries, oldest first, as yyyy-mm.
        var months: [String] { Array(Set(transactions.map(\.month))).sorted() }

        func expenses(in month: String) -> Double {
            transactions.filter { $0.month == month }.flatMap(\.postings)
                .filter { $0.account.hasPrefix("Expenses:") }.reduce(0) { $0 + $1.amount }
        }

        func income(in month: String) -> Double {
            -transactions.filter { $0.month == month }.flatMap(\.postings)
                .filter { $0.account.hasPrefix("Income:") }.reduce(0) { $0 + $1.amount }
        }

        /// Spending by top category (`Expenses:Food`), largest first.
        func categories(in months: Set<String>) -> [(account: String, amount: Double)] {
            var sums: [String: Double] = [:]
            for transaction in transactions where months.contains(transaction.month) {
                for posting in transaction.postings where posting.account.hasPrefix("Expenses:") {
                    let top = posting.account.split(separator: ":").prefix(2).joined(separator: ":")
                    sums[top, default: 0] += posting.amount
                }
            }
            return sums.map { ($0.key, $0.value) }.sorted { $0.amount > $1.amount }
        }

        func income(by month: Set<String>) -> [(account: String, amount: Double)] {
            var sums: [String: Double] = [:]
            for transaction in transactions where month.contains(transaction.month) {
                for posting in transaction.postings where posting.account.hasPrefix("Income:") {
                    sums[posting.account, default: 0] -= posting.amount
                }
            }
            return sums.map { ($0.key, $0.value) }.sorted { $0.amount > $1.amount }
        }

        func tagged(_ tag: String) -> [Transaction] { transactions.filter { $0.tags.contains(tag) } }

        /// The biggest single expenses in `months`, largest first.
        func largest(in months: Set<String>, count: Int) -> [(Transaction, Posting)] {
            transactions.filter { months.contains($0.month) }
                .flatMap { transaction in
                    transaction.postings.filter { $0.account.hasPrefix("Expenses:") }.map { (transaction, $0) }
                }
                .sorted { $0.1.amount > $1.1.amount }
                .prefix(count).map { $0 }
        }
    }

    static let categoryNames: [String: String] = [
        "Expenses:Housing": "居住", "Expenses:Food": "餐饮", "Expenses:Transport": "交通",
        "Expenses:Communication": "通信", "Expenses:Digital": "数字订阅", "Expenses:Shopping": "购物",
        "Expenses:Health": "健康", "Expenses:Entertainment": "娱乐", "Expenses:Social": "人情",
        "Expenses:Travel": "旅行", "Expenses:Education": "学习", "Expenses:Insurance": "保险",
        "Expenses:Fees": "手续费",
        "Income:Salary": "工资", "Income:Bonus": "年终奖", "Income:Benefits:HousingFund": "公积金",
        "Income:Interest": "利息收益", "Income:SideProject": "副业", "Income:Reimbursement": "报销",
        "Income:Social:RedPacket": "红包",
    ]

    static func name(_ account: String) -> String {
        categoryNames[account] ?? String(account.split(separator: ":").last ?? "")
    }
}

// MARK: - Builder

private struct SeedBuilder {
    let facts: LedgerDemoMode.Facts
    let now: Date
    let calendar: Calendar
    var conversations: [LedgerAgentSavedConversation] = []
    var artifacts: [LedgerAgentArtifactRecord] = []

    init(facts: LedgerDemoMode.Facts, now: Date, calendar: Calendar) {
        self.facts = facts
        self.now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        self.calendar = calendar
    }

    /// The last whole month and the one before it, and the six whole months
    /// up to the last one.
    private var complete: [String] {
        let months = facts.months
        return months.last.map { String(facts.today.prefix(7)) == $0 ? Array(months.dropLast()) : months } ?? []
    }

    mutating func build() -> LedgerDemoMode.Seed {
        let months = complete
        guard months.count >= 6 else { return .init(conversations: [], artifacts: [], memory: [:]) }
        monthComparison(last: months[months.count - 1], previous: months[months.count - 2], minutesAgo: 26)
        savings(months: Array(months.suffix(6)), minutesAgo: 60 * 5)
        yearDashboard(months: months, minutesAgo: 60 * 24 + 40)
        emergencyFund(minutesAgo: 60 * 24 * 2 + 15)
        trip(minutesAgo: 60 * 24 * 3 + 70)
        budget(months: Array(months.suffix(3)), minutesAgo: 60 * 24 * 5 + 10)
        return .init(conversations: conversations, artifacts: artifacts, memory: Self.memory)
    }

    // MARK: Conversations

    private mutating func monthComparison(last: String, previous: String, minutesAgo: Int) {
        let spent = facts.expenses(in: last), before = facts.expenses(in: previous)
        let income = facts.income(in: last)
        let now = facts.categories(in: [last]), then = Dictionary(facts.categories(in: [previous]).map { ($0.account, $0.amount) },
                                                                   uniquingKeysWith: +)
        let top = Array(now.prefix(6))
        let change = before == 0 ? 0 : (spent - before) / before
        let biggest = top.map { ($0.account, $0.amount - (then[$0.account] ?? 0)) }.max { abs($0.1) < abs($1.1) }
        let visual = object([
            "title": "\(monthTitle(last))支出", "unit": "元",
            "blocks": [
                object(["type": "stats", "variant": "hero", "style": object(["card": true, "footnote": "不含转账和信用卡还款"]),
                        "items": [
                            object(["label": "\(monthTitle(last))支出", "value": round2(spent), "delta": round4(change),
                                    "deltaLabel": "较\(monthTitle(previous))", "better": "lower"]),
                            object(["label": "收入", "value": round2(income)]),
                            object(["label": "结余", "value": round2(income - spent)]),
                        ]]),
                object(["type": "chart", "kind": "bar", "title": "分类对比", "showValues": false,
                        "labels": top.map { LedgerDemoMode.name($0.account) },
                        "series": [
                            object(["name": monthTitle(previous), "values": top.map { round2(then[$0.account] ?? 0) }, "color": "gray"]),
                            object(["name": monthTitle(last), "values": top.map { round2($0.amount) }]),
                        ]]),
                object(["type": "actions", "items": [
                    object(["label": "看\(monthTitle(last))月报", "link": "ledger://report?period=month&start=\(last)-01"]),
                    object(["label": "哪些开销可以省？", "ask": "\(monthTitle(last))哪些开销可以省一点？"]),
                ]]),
            ],
        ])
        var reply = "\(monthTitle(last))一共花了 **\(money(spent)) 元**，"
        reply += change >= 0 ? "比\(monthTitle(previous))多 \(percent(change))。" : "比\(monthTitle(previous))少 \(percent(-change))。"
        if let biggest {
            let verb = biggest.1 >= 0 ? "多花了" : "少花了"
            reply += "变化最大的是**\(LedgerDemoMode.name(biggest.0))**，\(verb) \(money(abs(biggest.1))) 元。"
        }
        reply += "\n\n```visual\n\(json(visual))\n```\n\n房租每月固定 5,800 元，占了支出的一大块；可以压缩的主要在餐饮和购物。要我按商户再拆一层吗？"
        let range = monthRange(last)
        add(question: "\(monthTitle(last))钱都花哪了？跟\(monthTitle(previous))比呢？", reply: reply,
            title: "\(monthTitle(last))支出对比", minutesAgo: minutesAgo, pinned: true,
            thinking: "先拿两个月的汇总，再按一级分类分组对比。",
            calls: [
                call("get_ledger_summary", ["start": range.start, "end": range.end],
                     preview: "支出 \(money(spent)) · 收入 \(money(income)) · \(facts.transactions.filter { $0.month == last }.count) 笔"),
                call("run_bql", ["query": "SELECT root(account, 2) AS category, sum(position) WHERE account ~ '^Expenses' AND year = \(last.prefix(4)) AND month IN (\(Int(previous.suffix(2)) ?? 0), \(Int(last.suffix(2)) ?? 0)) GROUP BY category, month"],
                     preview: "\(now.count * 2) 行"),
            ])
    }

    private mutating func savings(months: [String], minutesAgo: Int) {
        let incomes = months.map { facts.income(in: $0) }, spends = months.map { facts.expenses(in: $0) }
        let rates = zip(incomes, spends).map { $0 == 0 ? 0 : ($0 - $1) / $0 }
        let average = rates.reduce(0, +) / Double(max(rates.count, 1))
        let saved = zip(incomes, spends).reduce(0) { $0 + $1.0 - $1.1 }
        let visual = object([
            "title": "近 6 个月储蓄", "unit": "元",
            "blocks": [
                object(["type": "row", "blocks": [
                    object(["type": "gauge", "better": "higher", "items": [
                        object(["label": "平均储蓄率", "value": round4(average), "target": 0.3]),
                    ]]),
                    object(["type": "stats", "variant": "list", "items": [
                        object(["label": "6 个月共存下", "value": round2(saved)]),
                        object(["label": "月均支出", "value": round2(spends.reduce(0, +) / Double(spends.count))]),
                    ]]),
                ]]),
                object(["type": "chart", "kind": "bar", "title": "收入与支出", "height": 220,
                        "labels": months.map(monthTitle),
                        "series": [
                            object(["name": "收入", "values": incomes.map(round2), "color": "green"]),
                            object(["name": "支出", "values": spends.map(round2), "color": "red"]),
                        ]]),
                object(["type": "chart", "kind": "line", "title": "储蓄率", "axis": "percent",
                        "labels": months.map(monthTitle),
                        "series": [object(["name": "储蓄率", "values": rates.map(round4)])]]),
            ],
        ])
        let low = zip(months, rates).min { $0.1 < $1.1 }
        var reply = "近 6 个月平均储蓄率 **\(percent(average))**，一共存下 \(money(saved)) 元，高于常说的 30% 目标。"
        if let low { reply += "最低的是\(monthTitle(low.0))（\(percent(low.1))），那个月有大额支出。" }
        reply += "\n\n```visual\n\(json(visual))\n```\n\n结余大多在招行储蓄卡和余额宝里。想让钱多赚一点，可以把超过 6 个月开支的部分转去定投或短期理财。"
        add(question: "最近半年每个月能存下多少？储蓄率怎么样？", reply: reply, title: "半年储蓄率",
            minutesAgo: minutesAgo, thinking: "逐月算收入减支出，再除以收入。",
            calls: [call("run_bql", ["query": "SELECT year, month, sum(position) WHERE account ~ '^(Income|Expenses)' GROUP BY year, month, root(account, 1)"],
                         preview: "\(months.count * 2) 行")])
    }

    private mutating func yearDashboard(months: [String], minutesAgo: Int) {
        let year = Set(months)
        let categories = facts.categories(in: year)
        let incomes = facts.income(by: year)
        let spent = categories.reduce(0) { $0 + $1.amount }, earned = incomes.reduce(0) { $0 + $1.amount }
        let recent = Array(months.suffix(6))
        let matrixRows: [Any] = categories.prefix(7).map { category in
            object(["label": LedgerDemoMode.name(category.account),
                    "values": recent.map { month in
                        round2(facts.categories(in: [month]).first { $0.account == category.account }?.amount ?? 0)
                    }])
        }
        var flows: [Any] = incomes.prefix(5).map { object(["from": LedgerDemoMode.name($0.account), "to": "收入", "value": round2($0.amount)]) }
        flows += categories.prefix(6).map { object(["from": "收入", "to": LedgerDemoMode.name($0.account), "value": round2($0.amount)]) }
        let rest = categories.dropFirst(6).reduce(0) { $0 + $1.amount }
        if rest > 0 { flows.append(object(["from": "收入", "to": "其他", "value": round2(rest)])) }
        if earned > spent { flows.append(object(["from": "收入", "to": "结余", "value": round2(earned - spent)])) }
        let big: [Any] = facts.largest(in: year, count: 8).map { transaction, posting in
            object(["date": transaction.date, "payee": transaction.payee, "narration": transaction.narration,
                    "account": posting.account, "amount": -round2(posting.amount), "tags": transaction.tags])
        }
        let spec = object([
            "id": "year-dashboard", "title": "年度收支看板",
            "summary": "\(monthTitle(months.first!))到\(monthTitle(months.last!))的收入、支出和去向",
            "unit": "元",
            "blocks": [
                object(["type": "stats", "variant": "hero", "style": object(["card": true]), "items": [
                    object(["label": "全年结余", "value": round2(earned - spent)]),
                    object(["label": "收入", "value": round2(earned)]),
                    object(["label": "支出", "value": round2(spent)]),
                ]]),
                object(["type": "tabs", "tabs": [
                    object(["label": "去向", "blocks": [object(["type": "sankey", "flows": flows])]]),
                    object(["label": "构成", "blocks": [object(["type": "treemap", "items": categories.prefix(10).map {
                        object(["label": LedgerDemoMode.name($0.account), "value": round2($0.amount),
                                "link": "ledger://accounts?account=\($0.account)"])
                    }])]]),
                    object(["label": "按月", "blocks": [object(["type": "matrix", "totals": true,
                                                                 "columns": recent.map(monthTitle), "rows": matrixRows])]]),
                ]]),
                object(["type": "transactions", "title": "最大的几笔", "items": big]),
                object(["type": "note", "variant": "muted", "text": "数据来自账本，重新让 Pilot 刷新即可更新到最新月份。"]),
            ],
        ])
        let source = json(spec)
        let reply = "做好了，放在「产物」里，随时能打开：\n\n```artifact\n\(source)\n```\n\n一年收入 \(money(earned)) 元、支出 \(money(spent)) 元，结余率 \(percent(earned == 0 ? 0 : (earned - spent) / earned))。看板分「去向」「构成」「按月」三页，点分类能直接跳到账户明细。"
        let ids = add(question: "帮我做一个年度收支看板，以后随时能打开看", reply: reply, title: "年度收支看板",
                      minutesAgo: minutesAgo, thinking: "先读组件手册，再按年汇总收入来源、支出分类和逐月数据。",
                      calls: [
                          call("load_skill", ["name": "ledger-visuals"], preview: "图表和产物组件手册"),
                          call("run_bql", ["query": "SELECT root(account, 2) AS category, sum(position) WHERE account ~ '^(Income|Expenses)' GROUP BY category"],
                               preview: "\(categories.count + incomes.count) 行"),
                          call("run_bql", ["query": "SELECT year, month, root(account, 2), sum(position) WHERE account ~ '^Expenses' GROUP BY 1, 2, 3"],
                               preview: "\(categories.count * recent.count) 行"),
                      ])
        record(artifact: source, conversation: ids.conversation, message: ids.reply, minutesAgo: minutesAgo)
    }

    private mutating func emergencyFund(minutesAgo: Int) {
        let source = """
        {"id":"emergency-fund","title":"应急金计算器","summary":"按近 6 个月平均支出，算现金和余额宝够撑几个月"}
        <style>
        .card{background:var(--sunken);border-radius:12px;padding:14px 16px;margin:12px 0}
        .big{font-size:30px;font-weight:600}
        .meta{color:var(--meta);font-size:13px}
        input[type=range]{width:100%;accent-color:var(--ink)}
        .bar{height:10px;border-radius:5px;background:var(--rule);overflow:hidden;margin-top:10px}
        .fill{height:100%;background:var(--income)}
        .bad{color:var(--expense)}.good{color:var(--income)}
        </style>
        <div class="card"><div class="meta">近 6 个月平均月支出</div><div class="big num" id="avg">…</div></div>
        <div class="card"><div class="meta">现金、储蓄卡和余额宝</div><div class="big num" id="cash">…</div>
        <div class="bar"><div class="fill" id="fill" style="width:0"></div></div><div class="meta" id="cover"></div></div>
        <label class="meta">目标：撑 <b id="months-label">6</b> 个月</label>
        <input type="range" id="months" min="1" max="24" value="6">
        <div class="card"><div class="meta">需要的应急金</div><div class="big num" id="need">…</div><div class="meta" id="gap"></div></div>
        <p class="meta" id="error"></p>
        <button id="ask">问 Pilot 怎么安排多出来的钱</button>
        <script>
        (async () => {
          const $ = (id) => document.getElementById(id);
          let avg = 0, cash = 0;
          const render = () => {
            const months = Number($("months").value);
            $("months-label").textContent = months;
            const need = avg * months;
            $("need").textContent = ledger.format(need, 0);
            const gap = cash - need;
            $("gap").innerHTML = gap >= 0
              ? `<span class="good">已够，多出 ${ledger.format(gap, 0)}</span>`
              : `<span class="bad">还差 ${ledger.format(-gap, 0)}</span>`;
            const cover = avg > 0 ? cash / avg : 0;
            $("cover").textContent = `够撑 ${cover.toFixed(1)} 个月`;
            $("fill").style.width = Math.min(100, cover / 24 * 100) + "%";
          };
          try {
            const start = new Date(ledger.today);
            start.setMonth(start.getMonth() - 6);
            const from = start.toISOString().slice(0, 10);
            const spent = await ledger.rows(`SELECT sum(convert(position, '${ledger.currency}')) AS total WHERE account ~ '^Expenses' AND date >= ${from}`);
            avg = Number(spent[0]?.total || 0) / 6;
            const held = await ledger.rows(`SELECT sum(convert(position, '${ledger.currency}')) AS total WHERE account ~ '^Assets:CN:(Bank|Wechat|Alipay:Balance|Alipay:Yuebao)'`);
            cash = Number(held[0]?.total || 0);
            $("avg").textContent = ledger.format(avg, 0);
            $("cash").textContent = ledger.format(cash, 0);
            render();
          } catch (error) {
            $("error").textContent = "查询没有成功：" + error.message;
          }
          $("months").addEventListener("input", render);
          $("ask").addEventListener("click", () => ledger.ask("应急金之外多出来的钱，怎么安排比较好？"));
        })();
        </script>
        """
        let reply = "这是一个可以拖动的计算器，每次打开都会重新查询账本，所以数字总是最新的：\n\n```artifact-html\n\(source)\n```\n\n按现在的支出水平，现金和余额宝已经远超 6 个月的应急金。拖动滑块可以看不同目标下还差多少。"
        let ids = add(question: "做一个应急金计算器，看看我的存款够撑几个月", reply: reply, title: "应急金计算器",
                      minutesAgo: minutesAgo, thinking: "原生组件做不了滑块交互，用 HTML 产物；先确认查询的列名。",
                      calls: [
                          call("load_skill", ["name": "ledger-visuals", "file": "html.md"], preview: "高级 HTML 产物"),
                          call("run_bql", ["query": "SELECT sum(convert(position, 'CNY')) AS total WHERE account ~ '^Expenses' AND date >= \(facts.today.prefix(4))-01-01"],
                               preview: "1 行"),
                      ])
        record(artifact: source, conversation: ids.conversation, message: ids.reply, minutesAgo: minutesAgo)
    }

    private mutating func trip(minutesAgo: Int) {
        let entries = facts.tagged("tokyo-trip")
        guard let first = entries.first, let last = entries.last else { return }
        var sums: [String: Double] = [:]
        for posting in entries.flatMap(\.postings) where posting.account.hasPrefix("Expenses:") {
            sums[posting.account, default: 0] += posting.amount
        }
        let total = sums.values.reduce(0, +)
        let names = ["Expenses:Travel:Tickets": "机票", "Expenses:Travel:Hotel": "住宿", "Expenses:Travel:Food": "吃饭",
                     "Expenses:Travel:Fun": "交通和门票", "Expenses:Shopping:Daily": "伴手礼"]
        let ranking: [Any] = sums.sorted { $0.value > $1.value }.map {
            object(["label": names[$0.key] ?? LedgerDemoMode.name($0.key), "value": round2($0.value),
                    "note": percent(total == 0 ? 0 : $0.value / total)])
        }
        let rows: [Any] = entries.prefix(12).compactMap { transaction in
            guard let posting = transaction.postings.first(where: { $0.account.hasPrefix("Expenses:") }) else { return nil }
            return object(["date": transaction.date, "payee": transaction.payee, "narration": transaction.narration,
                           "account": posting.account, "amount": -round2(posting.amount)])
        }
        let days = (calendar.dateComponents([.day], from: date(first.date), to: date(last.date)).day ?? 0) + 1
        let visual = object([
            "title": "东京之行", "subtitle": "\(first.date) 至 \(last.date)", "unit": "元",
            "blocks": [
                object(["type": "stats", "items": [
                    object(["label": "一共", "value": round2(total)]),
                    object(["label": "每天", "value": round2(total / Double(max(days, 1)))]),
                    object(["label": "笔数", "value": entries.count, "unit": "笔"]),
                ]]),
                object(["type": "ranking", "title": "花在哪", "items": ranking]),
                object(["type": "transactions", "variant": "compact", "items": rows]),
            ],
        ])
        let reply = "东京这趟 \(days) 天一共花了 **\(money(total)) 元**，机票和住宿占了大头。\n\n```visual\n\(json(visual))\n```\n\n这些流水都带着 `#tokyo-trip` 标签，在「事件」里也能看到这趟旅行的汇总。"
        add(question: "东京那趟一共花了多少？", reply: reply, title: "东京之行花费", minutesAgo: minutesAgo,
            thinking: "旅行的流水打了 tokyo-trip 标签，按标签搜。",
            calls: [call("search_transactions", ["query": "#tokyo-trip"], preview: "\(entries.count) 笔")])
    }

    private mutating func budget(months: [String], minutesAgo: Int) {
        let categories = facts.categories(in: Set(months)).filter { $0.account != "Expenses:Housing" && $0.account != "Expenses:Travel" }
        let lines = categories.prefix(5).map { "- \(LedgerDemoMode.name($0.account))：月均 \(money($0.amount / Double(months.count))) 元" }
        let reply = "过去 3 个月除房租和旅行外，花得最多的是：\n\n" + lines.joined(separator: "\n")
            + "\n\n预算想按哪种方式定？"
        let ask = LedgerAgentAsk(question: "预算怎么定？", options: ["按过去 3 个月平均", "在平均基础上省 10%", "我自己说每类多少"])
        add(question: "帮我把每月预算定一下", reply: reply, title: "定每月预算", minutesAgo: minutesAgo,
            thinking: "先看最近 3 个月各分类的月均，再问用户想要多紧的预算。",
            calls: [call("run_bql", ["query": "SELECT root(account, 2) AS category, sum(position) WHERE account ~ '^Expenses' AND date >= \(months.first ?? "")-01 GROUP BY category"],
                         preview: "\(categories.count) 行")],
            ask: ask, remembered: true)
    }

    // MARK: Records

    @discardableResult
    private mutating func add(question: String, reply: String, title: String, minutesAgo: Int, pinned: Bool = false,
                              thinking: String, calls: [LedgerAgentToolCall], ask: LedgerAgentAsk? = nil,
                              remembered: Bool = false) -> (conversation: UUID, reply: UUID) {
        let asked = now.addingTimeInterval(TimeInterval(-minutesAgo * 60))
        let conversation = UUID(), questionID = UUID(), replyID = UUID()
        let steps = [LedgerAgentStepRecord(kind: .thinking, text: thinking, durationMs: 1800)]
            + calls.map { LedgerAgentStepRecord(kind: .tool, call: $0) }
            + [LedgerAgentStepRecord(kind: .text, text: reply)]
        let messages = [
            LedgerAgentSavedConversation.Message(id: questionID, role: LedgerAgentMessage.Role.user.rawValue, text: question),
            LedgerAgentSavedConversation.Message(id: replyID, role: LedgerAgentMessage.Role.assistant.rawValue, text: reply,
                                                 toolCalls: calls, duration: 14, memory: remembered ? true : nil,
                                                 ask: ask, steps: steps),
        ]
        conversations.append(LedgerAgentSavedConversation(
            version: 2, id: conversation, createdAt: asked, updatedAt: asked.addingTimeInterval(14), messages: messages,
            generatedTitle: title, pinnedAt: pinned ? asked : nil, activeLeaf: replyID))
        return (conversation, replyID)
    }

    private mutating func record(artifact source: String, conversation: UUID, message: UUID, minutesAgo: Int) {
        guard let spec = LedgerAgentArtifactSpec(json: source) else { return }
        let date = now.addingTimeInterval(TimeInterval(-minutesAgo * 60 + 14))
        if let record = LedgerAgentArtifactRecord.recording(spec, in: nil, conversation: conversation, message: message, at: date) {
            artifacts.append(record)
        }
    }

    private func call(_ name: String, _ arguments: [String: String], preview: String) -> LedgerAgentToolCall {
        LedgerAgentToolCall(name: name, arguments: .object(arguments.mapValues { .string($0) }), isError: false,
                            callId: "demo-" + UUID().uuidString.prefix(8).lowercased(),
                            durationMs: Int.random(in: 40...220), preview: preview)
    }

    static let memory: [String: String] = [
        LedgerAgentMemoryLayout.indexName: """
        # 记忆

        - 在上海工作，工资每月 5 号发到招行储蓄卡（Assets:CN:Bank:CMB），公积金同日缴存。
        - 房租每月 1 号 5,800 元，从招行卡付给房东。
        - 招行信用卡每月 8 号全额还上月账单。
        - 通勤坐地铁，用支付宝付；咖啡多在瑞幸和 Manner。
        - 和朋友吃饭常先刷信用卡，对方那一半记到 Assets:Receivable:Friends，收到 AA 再冲掉。
        - 每月 15 号定投沪深300 2,000 元；16 号转 4,000 元进余额宝。
        - 目标：应急金至少 6 个月支出；储蓄率保持 30% 以上。
        - 旅行的流水打标签，比如 #tokyo-trip、#chengdu-trip。
        """,
    ]

    // MARK: Formatting

    private func monthTitle(_ month: String) -> String { "\(Int(month.suffix(2)) ?? 0) 月" }

    private func monthRange(_ month: String) -> (start: String, end: String) {
        let first = date(month + "-01")
        let last = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: first) ?? first
        return (month + "-01", Self.day.string(from: last))
    }

    private func date(_ text: String) -> Date { Self.day.date(from: text) ?? now }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func money(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: round2(value))) ?? String(value)
    }

    private func percent(_ ratio: Double) -> String { String(format: "%.0f%%", ratio * 100) }
    private func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }
    private func round4(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }

    /// Keys in a fixed order, so `json` writes the same text every time.
    private func object(_ pairs: KeyValuePairs<String, Any>) -> Ordered { Ordered(pairs: pairs.map { ($0.key, $0.value) }) }

    struct Ordered { let pairs: [(String, Any)] }

    private func json(_ value: Any) -> String {
        switch value {
        case let ordered as Ordered:
            return "{" + ordered.pairs.map { "\(json($0.0)):\(json($0.1))" }.joined(separator: ",") + "}"
        case let array as [Any]:
            return "[" + array.map(json).joined(separator: ",") + "]"
        case let string as String:
            let data = (try? JSONSerialization.data(withJSONObject: [string], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
            return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
        case let bool as Bool:
            return bool ? "true" : "false"
        case let int as Int:
            return String(int)
        case let double as Double:
            if double == double.rounded(), abs(double) < 1e15 { return String(Int(double)) }
            return String(double)
        default:
            return "null"
        }
    }
}
