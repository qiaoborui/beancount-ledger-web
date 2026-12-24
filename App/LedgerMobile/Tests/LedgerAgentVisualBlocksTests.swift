import CoreGraphics
import XCTest
@testable import LedgerMobile

final class LedgerAgentVisualBlocksTests: XCTestCase {
    /// Every `visual` example in the ledger-visuals skill, which the model
    /// copies, draws in full.
    func testSkillExamplesDecodeInFull() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let skill = root.appendingPathComponent("server/mobileagent/skills/ledger-visuals")
        let files = try FileManager.default.contentsOfDirectory(atPath: skill.path).filter { $0.hasSuffix(".md") }
        var examples = 0
        for file in files {
            let text = try String(contentsOf: skill.appendingPathComponent(file), encoding: .utf8)
            for case let .visual(visual) in LedgerAgentReplyText.segments(text) {
                XCTAssertFalse(visual.blocks.isEmpty, file)
                examples += 1
            }
            for fence in Self.fences(text, language: "visual") {
                XCTAssertEqual(LedgerAgentVisual.drops(json: fence), [], "\(file): \(fence.prefix(80))")
            }
        }
        XCTAssertGreaterThanOrEqual(examples, 5)
    }

    static func fences(_ text: String, language: String) -> [String] {
        var fences: [String] = [], lines: [Substring] = [], inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                if inside { fences.append(lines.joined(separator: "\n")) }
                inside = !inside && line.dropFirst(3).trimmingCharacters(in: .whitespaces) == language
                lines = []
            } else if inside {
                lines.append(line)
            }
        }
        return fences
    }

    func testUnitsFollowTheDataNotThePage() throws {
        // Its own unit wins, "" says none, and absent inherits.
        XCTAssertEqual(LedgerAgentVisual.unit("USD", inherited: "元", label: "余额"), "USD")
        XCTAssertEqual(LedgerAgentVisual.unit("", inherited: "元", label: "评分"), "")
        XCTAssertEqual(LedgerAgentVisual.unit(nil, inherited: "元", label: "支出"), "元")
        // A currency never lands on a count, nor an inherited one on a rate.
        XCTAssertEqual(LedgerAgentVisual.unit("元", inherited: nil, label: "每月交易笔数（近半年）趋势"), "")
        XCTAssertEqual(LedgerAgentVisual.unit(nil, inherited: "USD", label: "消费次数"), "")
        XCTAssertEqual(LedgerAgentVisual.unit(nil, inherited: "元", label: "储蓄率"), "")
        XCTAssertEqual(LedgerAgentVisual.unit("元", inherited: nil, label: "美元汇率"), "元")
        XCTAssertEqual(LedgerAgentVisual.unit("次", inherited: "元", label: "消费次数"), "次")

        XCTAssertEqual(LedgerAgentVisual.amount(86, unit: ""), "86")
        XCTAssertEqual(LedgerAgentVisual.amount(412.6, unit: "USD"), "412.6 USD")
        XCTAssertEqual(LedgerAgentVisual.amount(32, unit: "%"), "32%")
        XCTAssertNil(LedgerAgentVisual.unitCaption(["", nil]))
        XCTAssertNotNil(LedgerAgentVisual.unitCaption(["元"]))
    }

    func testItemsAndSeriesDecodeTheirOwnUnits() throws {
        let json = #"{"unit":"元","blocks":[{"type":"chart","kind":"bar","title":"支出概况","labels":["9月"],"series":[{"name":"支出","values":[100]},{"name":"美股","values":[5],"unit":"USD"},{"name":"次数","values":[3],"kind":"line"}]},{"type":"stats","items":[{"label":"评分","value":4,"unit":""},{"label":"笔","value":8,"unit":"笔"}]},{"type":"compare","left":"9月","right":"10月","items":[{"label":"外卖","left":3,"right":4,"unit":"次"}]},{"type":"progress","items":[{"label":"健身","value":3,"target":12,"unit":"次"}]},{"type":"timeline","items":[{"date":"2026-10-05","title":"入金","value":100,"unit":"USD"}]}]}"#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard visual.blocks.count == 5, case let .chart(chart) = visual.blocks[0], case let .stats(stats) = visual.blocks[1],
              case let .compare(compare) = visual.blocks[2], case let .progress(progress) = visual.blocks[3],
              case let .timeline(timeline) = visual.blocks[4] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(chart.units(inherited: visual.unit), ["元", "USD", ""])
        XCTAssertEqual(stats.map(\.unit), ["", "笔"])
        XCTAssertEqual(compare.items.first?.unit, "次")
        XCTAssertEqual(progress.items.first?.unit, "次")
        XCTAssertEqual(timeline.items.first?.unit, "USD")
    }

    func testSankeyDropsLoopsAndColumnsByLongestPath() throws {
        let json = #"{"blocks":[{"type":"sankey","flows":[{"from":"工资","to":"招行","value":100},{"from":"招行","to":"餐饮","value":40},{"from":"工资","to":"餐饮","value":10},{"from":"餐饮","to":"工资","value":5},{"from":"招行","to":"招行","value":1},{"from":"a","to":"b","value":0}]}]}"#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard case let .sankey(sankey) = visual.blocks[0] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(sankey.flows.map(\.value), [100, 40, 10])
        XCTAssertEqual(sankey.nodes.map(\.name), ["工资", "招行", "餐饮"])
        XCTAssertEqual(sankey.nodes.map(\.column), [0, 1, 2])
        XCTAssertEqual(sankey.nodes.map(\.value), [110, 100, 50])

        let layout = sankey.layout(width: 300, height: 200, nodeWidth: 10, gap: 10)
        // The tallest column fills the height.
        XCTAssertEqual(layout.frames[0].height, 200, accuracy: 0.001)
        XCTAssertEqual(layout.frames[2].maxX, 300, accuracy: 0.001)
        // A node's outgoing bands stack without overlap.
        let fromWage = layout.bands.filter { sankey.flows[$0.flow].from == "工资" }.sorted { $0.fromY < $1.fromY }
        XCTAssertEqual(fromWage[0].fromY + fromWage[0].thickness, fromWage[1].fromY, accuracy: 0.001)
    }

    func testSquarifyFillsTheBoxWithoutOverlap() {
        let box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let values: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let frames = LedgerAgentVisual.Treemap.squarify(values, in: box)
        XCTAssertEqual(frames.count, values.count)
        let area = frames.reduce(0) { $0 + Double($1.width * $1.height) }
        XCTAssertEqual(area, 60000, accuracy: 0.5)
        for (index, frame) in frames.enumerated() {
            XCTAssertEqual(Double(frame.width * frame.height) / 60000, values[index] / 24, accuracy: 0.001)
            XCTAssertTrue(box.insetBy(dx: -0.01, dy: -0.01).contains(frame), "\(frame)")
            for other in frames[(index + 1)...] {
                XCTAssertLessThan(Double(frame.intersection(other).width * frame.intersection(other).height), 0.01)
            }
        }
        XCTAssertEqual(LedgerAgentVisual.Treemap.squarify([0, 0], in: box), [.zero, .zero])
    }

    func testGaugeMatrixAndTransactionsDecodeLeniently() throws {
        let json = #"""
        {"blocks":[
         {"type":"gauge","items":[{"label":"储蓄率","value":"34%"},{"label":"应急金","value":42000,"max":60000,"target":50000},{"label":"坏","value":1,"max":0}]},
         {"type":"matrix","columns":["9月","10月","11月"],"rows":[{"label":"餐饮","values":[1600,"1,820.5"]},{"label":"旅行","values":[null,1280,""]}],"totals":true},
         {"type":"transactions","items":[{"date":"2026-10-05","payee":"东航","amount":-1280,"tags":["#国庆"]},{"date":"2026-10-05","narration":"报销","amount":"1280"},{"date":"2026-10-04","amount":-3},{"date":"2026-10-03","narration":"午饭","amount":-25}]}]}
        """#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        XCTAssertEqual(visual.blocks.count, 3)
        guard case let .gauge(gauge) = visual.blocks[0], case let .matrix(matrix) = visual.blocks[1],
              case let .transactions(list) = visual.blocks[2] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(gauge.items.map(\.label), ["储蓄率", "应急金"])
        XCTAssertEqual(gauge.items[1].ratio, 0.7, accuracy: 0.0001)
        XCTAssertEqual(matrix.rows[0].values, [1600, 1820.5, nil])
        XCTAssertEqual(matrix.rows[1].values, [nil, 1280, nil])
        XCTAssertEqual(matrix.columnTotals, [1600, 3100.5, 0])
        XCTAssertEqual(matrix.peak, 1820.5)
        XCTAssertEqual(list.items.count, 3)
        XCTAssertEqual(list.items[0].tags, ["国庆"])
        XCTAssertEqual(list.days(list.items).map(\.items.count), [2, 1])
        XCTAssertEqual(list.items[2].destination?.absoluteString, "ledger://transactions?date=2026-10-03")
        XCTAssertEqual(LedgerAgentVisual.drops(json: json), ["blocks.0.items.2", "blocks.2.items.2"])
    }

    func testTreemapKeepsOneLevelOfPositiveChildren() throws {
        let json = #"{"blocks":[{"type":"treemap","items":[{"label":"餐饮","value":30,"children":[{"label":"外卖","value":20,"children":[{"label":"深","value":1}]},{"label":"退款","value":-5}]},{"label":"零","value":0}]}]}"#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard case let .treemap(treemap) = visual.blocks[0] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(treemap.items.map(\.label), ["餐饮"])
        XCTAssertEqual(treemap.items[0].children.map(\.label), ["外卖"])
        XCTAssertEqual(treemap.items[0].children[0].children, [])
    }

    func testStyleWrapsBlocksAndPlainBlocksStayPlain() throws {
        let json = #"""
        {"blocks":[
         {"type":"note","text":"无样式"},
         {"type":"stats","variant":"HERO","style":{"card":true,"accent":"income","footnote":"截至 10-31","columns":2},"items":[{"label":"结余","value":8240}]},
         {"type":"section","title":"明细","accent":"nope","blocks":[{"type":"ranking","variant":"compact","items":[{"label":"a","value":1}]}]}]}
        """#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard case .note = visual.blocks[0] else { return XCTFail("\(visual.blocks[0])") }
        guard case let .styled(.stats(stats), style) = visual.blocks[1] else { return XCTFail("\(visual.blocks[1])") }
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(style, .init(card: true, accent: .green, footnote: "截至 10-31", variant: "hero", columns: 2, scale: nil))
        // An unknown accent is ignored, so the section stays plain; its child keeps its variant.
        guard case let .section(section) = visual.blocks[2],
              case let .styled(.ranking, inner) = section.blocks[0] else { return XCTFail("\(visual.blocks[2])") }
        XCTAssertEqual(inner.variant, "compact")
        XCTAssertEqual(LedgerAgentVisual.drops(json: json), [])
    }

    func testStyledContainersStillObeyTheDepthLimit() throws {
        let leaf = #"{"type":"note","text":"x"}"#
        var block = leaf
        for _ in 0..<4 { block = #"{"type":"row","card":true,"blocks":["# + block + #"]}"# }
        let visual = try XCTUnwrap(LedgerAgentVisual(json: #"{"blocks":[{"type":"note","text":"top"},"# + block + "]}"))
        XCTAssertEqual(visual.blocks.count, 1)
    }

    func testChartOptionsDecode() throws {
        let json = #"{"blocks":[{"type":"chart","kind":"bar","stacked":"percent","showValues":true,"height":900,"axis":"Percent","labels":["9月","10月"],"series":[{"name":"实际","values":[1,2],"color":"expense"},{"name":"预测","values":[1,3],"kind":"line","dashed":true,"curve":"step"}]}]}"#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard case let .chart(chart) = visual.blocks[0] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(chart.percent, true)
        XCTAssertEqual(chart.stacked, true)
        XCTAssertEqual(chart.showValues, true)
        XCTAssertEqual(chart.height, 480)
        XCTAssertEqual(chart.axis, "percent")
        XCTAssertEqual(chart.series[0].color, "red")
        XCTAssertEqual(chart.series[1].dashed, true)
        XCTAssertEqual(chart.series[1].curve, "step")
        // A plain chart block keeps none of them.
        let plain = try XCTUnwrap(LedgerAgentChart(json: #"{"type":"bar","labels":["a"],"series":[{"name":"s","values":[1]}]}"#))
        XCTAssertNil(plain.percent)
        XCTAssertNil(plain.series[0].color)
    }

    func testSignedTableColumnsAreNumeric() throws {
        let json = #"{"blocks":[{"type":"table","columns":["账户",{"title":"变化","format":"signed"}],"rows":[["招行","+3,200"],["信用卡","-1280"]]}]}"#
        let visual = try XCTUnwrap(LedgerAgentVisual(json: json))
        guard case let .table(table) = visual.blocks[0] else { return XCTFail("\(visual.blocks)") }
        XCTAssertEqual(table.columns.map(\.signed), [false, true])
        XCTAssertTrue(table.columns[1].numeric)
    }

    func testMonthCalendarStartsOnMonday() throws {
        let days = ["2026-11-03", "2026-10-31", "2026-11-30"].compactMap(LedgerAgentVisual.day)
        let months = LedgerAgentVisual.months(of: days)
        XCTAssertEqual(months.map(LedgerAgentVisual.dayString), ["2026-10-01", "2026-11-01"])
        // 2026-11-01 is a Sunday: six blanks, then 30 days, padded to 42.
        let cells = LedgerAgentVisual.calendarCells(month: months[1])
        XCTAssertEqual(cells.prefix(7).filter { $0 == nil }.count, 6)
        XCTAssertEqual(cells.compactMap { $0 }.count, 30)
        XCTAssertEqual(cells.count % 7, 0)
        XCTAssertEqual(cells[6].map(LedgerAgentVisual.dayString), "2026-11-01")
    }

    func testCompactNumbers() {
        XCTAssertEqual(LedgerAgentVisual.compact(8600), "8,600")
        XCTAssertEqual(LedgerAgentVisual.compact(12000), "1.2万")
        XCTAssertEqual(LedgerAgentVisual.compact(-345_000_000), "-3.45亿")
    }
}
