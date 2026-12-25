import XCTest
@testable import LedgerMobile

@MainActor
final class LedgerAgentLiveVisualTests: XCTestCase {
    private let period = LedgerAgentLiveVisual.Period(
        start: "2026-11-01", end: "2026-12-01", previousStart: "2026-10-01", previousEnd: "2026-11-01",
        today: "2026-11-20", label: "2026年11月")

    private func result(_ columns: [(String, String)], _ rows: [[BQLCell]], currency: String = "CNY") -> BQLResult {
        BQLResult(columns: columns.map { BQLColumn(name: $0.0, type: $0.1) }, rows: rows, query: "",
                  valuationCurrency: currency, limit: 1000, rowCount: rows.count)
    }

    private func resolve(_ json: String, _ answer: @escaping (String) throws -> BQLResult) async -> LedgerAgentVisual? {
        let resolved = await LedgerAgentLiveVisual.resolve(json: json, period: period) { try answer($0) }
        return LedgerAgentVisual(json: resolved)
    }

    func testPlaceholdersExpandToQuotedDatesOnce() {
        let query = "SELECT 1 WHERE date >= {start} AND date < '{end}' AND date >= {prev_start} AND date < \"{prev_end}\" AND date <= {today}"
        XCTAssertEqual(LedgerAgentLiveVisual.expand(query: query, period: period),
                       "SELECT 1 WHERE date >= '2026-11-01' AND date < '2026-12-01' AND date >= '2026-10-01' AND date < '2026-11-01' AND date <= '2026-11-20'")
    }

    func testPeriodGoesBackOneOfItself() {
        let month = LedgerAgentLiveVisual.Period(range: .month(year: 2026, month: 1))
        XCTAssertEqual([month.start, month.end, month.previousStart, month.previousEnd],
                       ["2026-01-01", "2026-02-01", "2025-12-01", "2026-01-01"])
        let calendar = Calendar(identifier: .gregorian)
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 3, day: 19))!
        let custom = LedgerAgentLiveVisual.Period(range: .custom(start: start, end: end))
        XCTAssertEqual([custom.previousStart, custom.previousEnd], ["2026-02-28", "2026-03-10"])
    }

    func testAnArtifactOfOnlyLiveBlocksIsKept() throws {
        let json = #"{"id":"board","title":"看板","blocks":[{"type":"chart","kind":"bar","query":"SELECT month, sum(value) AS total FROM postings GROUP BY month"}]}"#
        let spec = try XCTUnwrap(LedgerAgentArtifactSpec(json: json))
        XCTAssertTrue(spec.isLive)
        XCTAssertEqual(spec.title, "看板")
        XCTAssertFalse(try XCTUnwrap(LedgerAgentArtifactSpec(json: #"{"id":"a","title":"a","blocks":[{"type":"note","text":"x"}]}"#)).isLive)
    }

    func testChartFillsLabelsAndSeriesInMonthOrder() async throws {
        var asked: [String] = []
        let json = #"{"title":"{period}","blocks":[{"type":"chart","kind":"bar","title":"支出","query":"SELECT month, sum(value) AS total FROM postings WHERE date < {end} GROUP BY month ORDER BY month DESC","x":"month","y":[{"column":"total","name":"支出","color":"red"}]}]}"#
        let resolved = await resolve(json) { query in
            asked.append(query)
            return self.result([("month", "string"), ("total", "money")],
                               [[.string("2026-11"), .number(120_050)], [.string("2026-10"), .number(98_000)]])
        }
        let visual = try XCTUnwrap(resolved)
        XCTAssertEqual(asked, ["SELECT month, sum(value) AS total FROM postings WHERE date < '2026-12-01' GROUP BY month ORDER BY month DESC"])
        XCTAssertEqual(visual.title, "2026年11月")
        guard case let .chart(chart) = visual.blocks.first else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(chart.labels, [LedgerDateLabel.month(number: 10), LedgerDateLabel.month(number: 11)])
        XCTAssertEqual(chart.series.map(\.name), ["支出"])
        XCTAssertEqual(chart.series.first?.values, [980, 1200.5])
        XCTAssertEqual(chart.series.first?.color, "red")
    }

    func testChartSplitsSeriesByAColumnAndFlipsIncome() async throws {
        let json = #"{"blocks":[{"type":"chart","kind":"bar","query":"SELECT q","x":"month","by":"account","y":"total"}]}"#
        let resolved = await resolve(json) { _ in
            self.result([("month", "string"), ("account", "string"), ("total", "money")], [
                [.string("2026-10"), .string("Income:Salary"), .number(-2_000_000)],
                [.string("2026-11"), .string("Income:Salary"), .number(-2_000_000)],
                [.string("2026-11"), .string("Income:Bonus"), .number(-50_000)],
            ])
        }
        let visual = try XCTUnwrap(resolved)
        guard case let .chart(chart) = visual.blocks.first else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(chart.series.map(\.name), ["Salary", "Bonus"])
        XCTAssertEqual(chart.series.map(\.values), [[20_000, 20_000], [0, 500]])
    }

    func testRankingShortensAccountsAndLinksThem() async throws {
        let json = #"{"blocks":[{"type":"ranking","query":"SELECT q","label":"account","value":"total"}]}"#
        let resolved = await resolve(json) { _ in
            self.result([("account", "string"), ("total", "money")],
                        [[.string("Expenses:Food:Dining"), .number(30_000)], [.string("Expenses:Transport"), .number(10_000)]])
        }
        let visual = try XCTUnwrap(resolved)
        guard case let .ranking(ranking) = visual.blocks.first else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(ranking.items.map(\.label), ["Dining", "Transport"])
        XCTAssertEqual(ranking.items.map(\.value), [300, 100])
        XCTAssertEqual(ranking.items.first?.link?.absoluteString, "ledger://accounts?account=Expenses:Food:Dining")
    }

    func testStatsTakeAValueAndADeltaAgainstThePreviousPeriod() async throws {
        let json = #"{"blocks":[{"type":"stats","items":[{"label":"支出","query":"SELECT sum(value) WHERE date >= {start}","compare":"SELECT sum(value) WHERE date >= {prev_start}","better":"lower"},{"label":"收入","negate":true,"query":"SELECT income"},{"label":"固定","value":3}]}]}"#
        let resolved = await resolve(json) { query in
            let cents: Double = query.contains("2026-10-01") ? 100_000 : query == "SELECT income" ? -500_000 : 150_000
            return self.result([("total", "money")], [[.number(cents)]])
        }
        let visual = try XCTUnwrap(resolved)
        guard case let .stats(stats) = visual.blocks.first else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(stats.map(\.value), [1500, 5000, 3])
        XCTAssertEqual(stats.first?.delta ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(stats.first?.better, .lower)
    }

    func testUnitsComeFromTheResult() async throws {
        let json = #"{"unit":"元","blocks":[{"type":"chart","kind":"bar","query":"SELECT month, count(*) AS n FROM transactions GROUP BY month"},{"type":"chart","kind":"bar","unit":"笔","query":"SELECT month, count(*) AS n FROM transactions GROUP BY month"},{"type":"ranking","query":"SELECT payee, sum(value) AS total FROM postings GROUP BY payee"},{"type":"ranking","query":"SELECT payee, sum(amount) AS value FROM postings WHERE currency = 'HKD' GROUP BY payee"},{"type":"chart","kind":"line","query":"SELECT month, currency, sum(amount) AS total FROM postings GROUP BY month, currency","by":"currency"},{"type":"stats","items":[{"label":"交易","query":"SELECT count(*) AS n FROM transactions"},{"label":"支出","query":"SELECT sum(value) AS total FROM postings"}]}]}"#
        let resolved = await resolve(json) { query in
            let month = query.contains("SELECT month"), payee = query.contains("SELECT payee")
            if query.contains("month, currency") {
                return self.result([("month", "month"), ("currency", "string"), ("total", "money")],
                                   [[.string("2026-11"), .string("CNY"), .number(900)], [.string("2026-11"), .string("USD"), .number(500)]], currency: "USD")
            }
            let label: [(String, String)] = month ? [("month", "month")] : payee ? [("payee", "string")] : []
            let value = query.contains("count(") ? ("n", "number") : (query.contains("AS value") ? "value" : "total", "money")
            return self.result(label + [value], [label.map { _ in BQLCell.string("2026-11") } + [.number(800)]], currency: "USD")
        }
        let visual = try XCTUnwrap(resolved)
        guard visual.blocks.count == 6, case let .chart(count) = visual.blocks[0], case let .chart(named) = visual.blocks[1],
              case let .ranking(valued) = visual.blocks[2], case let .ranking(booked) = visual.blocks[3],
              case let .chart(split) = visual.blocks[4], case let .stats(stats) = visual.blocks[5] else {
            return XCTFail("\(visual.blocks)")
        }
        XCTAssertEqual(count.units(inherited: visual.unit), [""])
        XCTAssertEqual(named.units(inherited: visual.unit), ["笔"])
        XCTAssertEqual(valued.unit, "USD")
        XCTAssertEqual(booked.unit, "HKD")
        XCTAssertEqual(split.units(inherited: visual.unit), ["元", "USD"])
        XCTAssertEqual(stats.map(\.unit), ["", "USD"])
    }

    func testTableAndHeatmapFillTheirRows() async throws {
        let json = #"{"blocks":[{"type":"table","columns":["日期","金额"],"query":"SELECT t"},{"type":"heatmap","query":"SELECT h","date":"date","value":"total"}]}"#
        let resolved = await resolve(json) { _ in
            self.result([("date", "date"), ("total", "money")], [[.string("2026-11-03"), .number(-4_250)]])
        }
        let visual = try XCTUnwrap(resolved)
        guard visual.blocks.count == 2, case let .table(table) = visual.blocks[0], case let .heatmap(heatmap) = visual.blocks[1] else {
            return XCTFail("\(visual.blocks)")
        }
        XCTAssertEqual(table.rows.first?.cells, ["2026-11-03", "-42.50"])
        XCTAssertEqual(heatmap.days.first?.value, 42.5)
    }

    func testAFailingOrEmptyQueryBecomesACalloutAndTheRestDraws() async throws {
        let json = #"{"blocks":[{"type":"ranking","title":"分类","query":"SELECT broken"},{"type":"chart","kind":"bar","title":"空","query":"SELECT empty"},{"type":"chart","kind":"bar","query":"DELETE everything"},{"type":"note","text":"结论"}]}"#
        let resolved = await resolve(json) { query in
            if query == "SELECT broken" { throw LedgerAgentLiveVisual.LiveError("no such column") }
            return self.result([("month", "string"), ("total", "money")], [])
        }
        let visual = try XCTUnwrap(resolved)
        XCTAssertEqual(visual.blocks.count, 4)
        guard case let .callout(failure) = visual.blocks[0], case let .callout(empty) = visual.blocks[1],
              case let .callout(refused) = visual.blocks[2], case .note = visual.blocks[3] else {
            return XCTFail("\(visual.blocks)")
        }
        XCTAssertEqual(failure.title, "分类")
        XCTAssertTrue(failure.text.contains("no such column"))
        XCTAssertEqual(empty.kind, .info)
        XCTAssertEqual(refused.kind, .warn)
    }

    func testLiveBlocksInsideContainersResolve() async throws {
        let json = #"{"blocks":[{"type":"tabs","tabs":[{"label":"A","blocks":[{"type":"ranking","query":"SELECT q"}]},{"label":"B","blocks":[{"type":"row","blocks":[{"type":"ranking","query":"SELECT q"}]}]}]}]}"#
        var count = 0
        let resolved = await resolve(json) { _ in
            count += 1
            return self.result([("payee", "string"), ("total", "money")], [[.string("盒马"), .number(100)]])
        }
        let visual = try XCTUnwrap(resolved)
        XCTAssertEqual(count, 2)
        guard case let .tabs(tabs) = visual.blocks.first else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(tabs.count, 2)
    }

    /// The live artifacts the prompt and the skill show the model are live,
    /// and every query they write is one the page may run once expanded.
    func testPromptAndSkillExamplesAreLiveAndRunnable() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["server/mobileagent/skills/ledger-visuals/SKILL.md", "server/mobileagent/artifacts.go"]
        var examples = 0
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for fence in LedgerAgentVisualBlocksTests.fences(text, language: "artifact") + Self.goFences(text) {
                // The prompt's format line elides its blocks as [...].
                guard let spec = LedgerAgentArtifactSpec(json: fence), spec.isLive else { continue }
                examples += 1
                for match in fence.matches(of: try Regex(#""(?:query|compare)":"([^"]+)""#)) {
                    let expanded = LedgerAgentLiveVisual.expand(query: match.output[1].substring.map(String.init) ?? "", period: period)
                    XCTAssertTrue(LedgerAgentArtifactHTML.allows(query: expanded), expanded)
                    XCTAssertFalse(expanded.contains("{"), expanded)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(examples, 2)
    }

    /// The examples inside a Go prompt, whose fences are spliced in as
    /// "```artifact" strings between raw string literals.
    static func goFences(_ text: String) -> [String] {
        var fences: [String] = [], lines: [Substring] = [], inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.contains(#"+ "```artifact" +"#) {
                inside = true
                lines = []
            } else if inside, line.contains(#"+ "```" +"#) {
                fences.append(lines.joined(separator: "\n"))
                inside = false
            } else if inside {
                lines.append(line)
            }
        }
        return fences
    }

    func testOverviewEntriesKeepPinnedArtifacts() {
        let stored = OverviewEntry.stored(["retention", "artifact:spending-board", "artifact:Bad Id", "gone", "retention"])
        XCTAssertEqual(stored, [.section(.retention), .artifact("spending-board")])
        XCTAssertEqual(stored.map(\.rawValue), ["retention", "artifact:spending-board"])
        XCTAssertEqual(OverviewEntry.stored(nil), OverviewEntry.defaultEntries)
        XCTAssertEqual(OverviewEntry.stored([]), OverviewEntry.defaultEntries)
        XCTAssertEqual(OverviewEntry.stored(["artifact:only"]), [.artifact("only")])
    }
}
