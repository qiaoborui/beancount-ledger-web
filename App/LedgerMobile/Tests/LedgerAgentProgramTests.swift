import XCTest
@testable import LedgerMobile

@MainActor
final class LedgerAgentProgramTests: XCTestCase {
    private func engine() -> LedgerAgentProgramEngine { .init(today: "2026-11-20", currency: "CNY") }

    private func draw(_ code: String, complete: Bool = true) async throws -> LedgerAgentVisual {
        let output = await engine().load(.init(code: code, complete: complete))
        XCTAssertNil(output?.error, code)
        return try XCTUnwrap(LedgerAgentVisual(json: try XCTUnwrap(output?.visual)), output?.visual ?? "")
    }

    private func control(_ visual: LedgerAgentVisual?, _ index: Int = 0) -> LedgerAgentVisual.Control? {
        let controls = (visual?.blocks ?? []).compactMap { block -> LedgerAgentVisual.Control? in
            if case let .control(control) = block { return control }
            return nil
        }
        return controls.indices.contains(index) ? controls[index] : nil
    }

    private func visual(_ output: LedgerAgentProgramEngine.Output?) -> LedgerAgentVisual? {
        output?.visual.flatMap { LedgerAgentVisual(json: $0) }
    }

    private func stat(_ visual: LedgerAgentVisual?) -> Double? {
        for case let .stats(stats) in visual?.blocks ?? [] { return stats.first?.value }
        return nil
    }

    private static let calculator = """
    const [months, setMonths] = useState(6)
    const need = months * 1000
    <Visual title="应急金" unit="元">
      <Slider label="月数" value={months} min={1} max={24} onChange={setMonths} />
      <Stats><Stat label="需要" value={need} /></Stats>
      {months > 10 && <Note>超过 {months} 个月</Note>}
    </Visual>
    """

    func testASliderMovesWhatDependsOnIt() async throws {
        let engine = engine()
        let first = visual(await engine.load(.init(code: Self.calculator, complete: true)))
        XCTAssertEqual(first?.title, "应急金")
        XCTAssertEqual(stat(first), 6000)
        let slider = try XCTUnwrap(control(first))
        XCTAssertEqual(slider.kind, .slider(1...24, step: 1))
        let moved = visual(await engine.send(slider.handler, 12))
        XCTAssertEqual(stat(moved), 12000)
        XCTAssertEqual(moved?.blocks.last, .note("超过 12 个月"))
    }

    /// Every prefix compiles to something that runs, and once drawn a
    /// program keeps its state while the rest arrives.
    func testAProgramDrawsWhileItIsWritten() async throws {
        let engine = engine()
        var blocks: [Int] = [], moved = false
        for end in 1...Self.calculator.count {
            let code = String(Self.calculator.prefix(end))
            guard let output = await engine.load(.init(code: code, complete: false)) else { continue }
            XCTAssertNil(output.error, "\(output.error ?? "") in \(code)")
            guard let drawn = visual(output) else { continue }
            blocks.append(drawn.blocks.count)
            if !moved, let slider = control(drawn) {
                _ = await engine.send(slider.handler, 9)
                moved = true
            }
        }
        XCTAssertEqual(blocks, blocks.sorted())
        XCTAssertTrue(moved)
        let whole = await engine.load(.init(code: Self.calculator, complete: true))
        XCTAssertNil(whole?.error)
        let after = visual(await engine.answer(query: "", json: nil, error: nil))
        XCTAssertEqual(stat(after), 9000)
    }

    func testNestedBlocksAppearBeforeTheirContainerCloses() async throws {
        let code = "<Section title=\"明细\">\n<Note>一</Note>\n<Tabs><Tab label=\"a\"><Note>二</Note></Tab><Tab label=\"b\"><Note>三</Note><Note>四"
        let drawn = try await draw(code, complete: false)
        guard case let .section(section) = drawn.blocks.first, case let .tabs(tabs) = section.blocks.last else { return XCTFail("\(drawn)") }
        XCTAssertEqual(section.blocks.first, .note("一"))
        XCTAssertEqual(tabs[1].blocks, [.note("三"), .note("四")])
    }

    func testJavaScriptAroundElementsIsLeftAlone() async throws {
        let code = #"""
        import React from "react"
        // a <comment> with { braces
        const ratio = 10 / 2 / 5, small = 1<2 && 3 > 2
        const clean = "a/b<c>".replace(/[/<>{]/g, "-")
        const line = `共 ${[1, 2].map(n => `${n * 2}`).join("<")} 项`
        function Line({ label, children }) { return <Note>{label}：{children}</Note> }
        const items = []
        for (let i = 0; i < 3; i++) items.push(i)
        let n = 0
        while (n < 2) { n++ }
        export default function App() {
          const [on, setOn] = React.useState(true)
          return (
            <>
              {/* a comment */}
              <Line label={clean}>{line}</Line>
              {items.map(i => <Line key={i} label="第">{i} &amp; {n}</Line>)}
              {small ? <Line label="比">{ratio}</Line> : null}
              <Toggle label='开' value={on} onChange={setOn} />
            </>
          )
        }
        """#
        let drawn = try await draw(code)
        XCTAssertEqual(drawn.blocks.prefix(5), [.note("a-b-c-：共 2<4 项"), .note("第：0 & 2"), .note("第：1 & 2"), .note("第：2 & 2"), .note("比：1")])
        XCTAssertEqual(control(drawn)?.kind, .toggle)
    }

    func testPickerHandsBackTheOptionsValue() async throws {
        let engine = engine()
        let code = """
        const [term, setTerm] = useState("long")
        <Picker value={term} options={[{label: "短", value: "short"}, {label: "长", value: "long"}]} onChange={setTerm} />
        <Note>{term}</Note>
        """
        let first = visual(await engine.load(.init(code: code, complete: true)))
        let picker = try XCTUnwrap(control(first))
        XCTAssertEqual(picker.kind, .picker(["短", "长"]))
        XCTAssertEqual(picker.value, 1)
        let chosen = await engine.send(picker.handler, 0)
        XCTAssertEqual(visual(chosen)?.blocks.last, .note("short"))
    }

    func testStoppingWhatNeverEnds() async {
        for code in ["while (true) {}\n<Note>x</Note>", "for (;;) {}\n<Note>x</Note>", "const f = () => f()\nf()\n<Note>x</Note>",
                     "do {} while (true)\n<Note>x</Note>",
                     "const [n, set] = useState(0)\nset(n + 1)\n<Note>x</Note>"] {
            let output = await engine().load(.init(code: code, complete: true))
            XCTAssertNotNil(output?.error, code)
        }
    }

    func testTheSandboxHasNoWayOut() async throws {
        let code = """
        const names = ["fetch", "XMLHttpRequest", "WebSocket", "setTimeout", "document", "window", "eval", "Function", "require"]
        <Note>{names.filter(name => globalThis[name] !== undefined).join(",") || "无"} {String((() => {}).constructor)}</Note>
        """
        let drawn = try await draw(code)
        XCTAssertEqual(drawn.blocks, [.note("无 undefined")])
        // Asking or leaving needs a tap.
        let output = await engine().load(.init(code: "ask(\"hi\")\n<Note>x</Note>", complete: true))
        XCTAssertNotNil(output?.error)
        XCTAssertNil(output?.ask)
    }

    func testQueriesFillInAndFailuresAreSaid() async throws {
        let engine = engine()
        let code = """
        const rows = useQuery("SELECT 1")
        <Stats><Stat label="合计" value={rows[0].total} /></Stats>
        """
        let first = await engine.load(.init(code: code, complete: true))
        XCTAssertEqual(first?.queries, ["SELECT 1"])
        let reply = #"{"columns":[{"name":"total"}],"rows":[[12.5]]}"#
        let filled = await engine.answer(query: "SELECT 1", json: reply, error: nil)
        XCTAssertEqual(filled?.queries, [])
        XCTAssertEqual(stat(visual(filled)), 12.5)
    }

    func testAProgramRunsReadOnlyQueriesOnly() async throws {
        let program = LedgerAgentProgram(today: "2026-11-20", currency: "CNY")
        var asked: [String] = []
        let drawn = expectation(description: "drawn")
        let watching = program.$visual.sink { if $0 != nil { drawn.fulfill() } }
        program.show(.init(code: """
        const a = useQuery("SELECT sum(value) AS total")
        const b = useQuery("DELETE everything")
        <Stats><Stat label="合计" value={a[0]?.total ?? 0} /></Stats>
        """, complete: true))
        program.connect(run: { query in
            asked.append(query)
            return BQLResult(columns: [BQLColumn(name: "total", type: "money")], rows: [[.number(1250)]], query: query,
                             valuationCurrency: "CNY", limit: 1, rowCount: 1)
        }, ask: { _ in }, open: { _ in })
        await fulfillment(of: [drawn], timeout: 5)
        watching.cancel()
        XCTAssertEqual(asked, ["SELECT sum(value) AS total"])
        XCTAssertEqual(stat(program.visual), 12.5)
        guard case .callout? = program.visual?.blocks.first else { return XCTFail("the refused query is not said") }
    }

    func testAButtonAsksAndAFinishedReplyKeepsItsState() async throws {
        let code = "const [n, setN] = useState(3)\n<Stepper value={n} min={0} max={9} onChange={setN} />\n<Button label=\"问\" onClick={() => ask(\"选了 \" + n)} />"
        let start = String(code.prefix(code.count - 10))
        let program = LedgerAgentProgram.program(for: .init(code: start, complete: false), ledger: "a", today: "", currency: "")
        XCTAssertTrue(program === LedgerAgentProgram.program(for: .init(code: code, complete: true), ledger: "a", today: "", currency: ""))
        XCTAssertFalse(program === LedgerAgentProgram.program(for: .init(code: code, complete: true), ledger: "b", today: "", currency: ""))
        let drawn = expectation(description: "button"), asked = expectation(description: "asked")
        let watching = program.$visual.sink { [self] in if control($0, 1) != nil { drawn.fulfill() } }
        await fulfillment(of: [drawn], timeout: 5)
        watching.cancel()
        var question = ""
        program.connect(run: { _ in throw CancellationError() }, ask: { question = $0; asked.fulfill() }, open: { _ in })
        program.send(try XCTUnwrap(control(program.visual, 0)).handler, 5)
        program.send(try XCTUnwrap(control(program.visual, 1)).handler, 0, isTap: true)
        await fulfillment(of: [asked], timeout: 5)
        XCTAssertEqual(question, "选了 5")
    }

    func testProblemsReachTheNextTurn() {
        XCTAssertEqual(LedgerAgentReplyText.renderWarnings("```visual-jsx\n<Note>好</Note>\n```"), [])
        for code in ["<Note>好", "<Foo />", "<Chart kind=\"bar\" />", "const a = ;\n<Note>x</Note>", "<Slider value={1} />"] {
            XCTAssertEqual(LedgerAgentReplyText.renderWarnings("```visual-jsx\n\(code)\n```").count, 1, code)
        }
    }

    func testSkillExamplesRun() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("server/mobileagent/skills/ledger-visuals/jsx.md"), encoding: .utf8)
        let examples = LedgerAgentVisualBlocksTests.fences(text, language: "visual-jsx")
        XCTAssertEqual(examples.count, 2)
        XCTAssertEqual(LedgerAgentReplyText.renderWarnings(text), [])
        let engine = engine()
        let waiting = await engine.load(.init(code: examples[1], complete: true))
        let query = try XCTUnwrap(waiting?.queries.first)
        let filled = await engine.answer(query: query, json: #"{"columns":[{"name":"account"},{"name":"total"}],"rows":[["Expenses:Food",80],["Expenses:Home",20]]}"#, error: nil)
        XCTAssertNil(filled?.error)
        XCTAssertEqual(LedgerAgentVisual.drops(json: try XCTUnwrap(filled?.visual)), [])
        XCTAssertEqual(visual(filled)?.blocks.last, .styled(.note("一共 100 元。"), { var style = LedgerAgentVisual.Style(); style.variant = "muted"; return style }()))
    }
}
