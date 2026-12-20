import Combine
import Foundation
import JavaScriptCore

/// A `visual-jsx` block as the reply wrote it.
struct LedgerAgentProgramSource: Equatable, Sendable {
    var code: String
    /// False while the reply is still writing it, or when it was stopped.
    var complete: Bool
}

/// Runs one program in its own JavaScriptCore context, off the main thread.
/// The context has no network, files, timers or page: only the language and
/// `LedgerAgentProgramRuntime`. What it reads of the ledger are the results
/// of read-only queries the app ran for it.
final class LedgerAgentProgramEngine: @unchecked Sendable {
    struct Output: Equatable, Sendable {
        /// The `LedgerAgentVisual` JSON drawn.
        var visual: String?
        /// Queries the drawing still waits for.
        var queries: [String] = []
        var error: String?
        var ask: String?
        var open: String?
    }

    /// How long a call may take before its answer is given up on. Loops stop
    /// themselves sooner; this is for what no check runs in, such as a regex.
    static let patience: TimeInterval = 3

    private let queue = DispatchQueue(label: "app.beancount.ledger.agent-program", qos: .userInitiated)
    /// Touched on `queue` only.
    private var context: JSContext?
    private var loaded: String?
    private let constants: String

    init(today: String, currency: String) {
        let data = try? JSONEncoder().encode(["today": today, "currency": currency])
        constants = data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Loads the program, or more of it: state already set is kept. Nil when
    /// nothing changed since the last load.
    func load(_ source: LedgerAgentProgramSource) async -> Output? {
        await run { $0.loadNow(source) }
    }

    func answer(query: String, json: String?, error: String?) async -> Output? {
        await run { $0.call("answer", [query, json ?? NSNull(), error ?? NSNull()]) }
    }

    func send(_ handler: String, _ value: Double) async -> Output? {
        await run { $0.call("send", [handler, value]) }
    }

    /// What stops a finished program from drawing, found without the ledger:
    /// a program waiting for a query counts as fine.
    static func problem(in code: String) -> String? {
        let engine = LedgerAgentProgramEngine(today: "2026-01-01", currency: "CNY")
        let done = DispatchSemaphore(value: 0)
        let box = Answer()
        engine.queue.async {
            box.output = engine.loadNow(.init(code: code, complete: true))
            done.signal()
        }
        guard done.wait(timeout: .now() + 1) == .success else { return String(localized: "运行太久") }
        guard let output = box.output else { return nil }
        if let error = output.error { return output.queries.isEmpty ? error : nil }
        guard output.queries.isEmpty, let visual = output.visual else { return nil }
        let drops = LedgerAgentVisual.drops(json: visual)
        if !drops.isEmpty { return drops.joined(separator: "、") }
        return LedgerAgentVisual(json: visual) == nil ? String(localized: "没有画出任何内容") : nil
    }

    private final class Answer: @unchecked Sendable { var output: Output? }

    private func run(_ work: @escaping @Sendable (LedgerAgentProgramEngine) -> Output?) async -> Output? {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            queue.async { once.resume(work(self)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.patience) {
                once.resume(Output(error: String(localized: "运行太久")))
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Output?, Never>?
        init(_ continuation: CheckedContinuation<Output?, Never>) { self.continuation = continuation }
        func resume(_ output: Output?) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: output)
        }
    }

    private func loadNow(_ source: LedgerAgentProgramSource) -> Output? {
        let script: String
        do {
            script = try LedgerAgentJSX.compile(source.code, partial: !source.complete)
        } catch {
            return Output(error: error.localizedDescription)
        }
        guard script != loaded else { return nil }
        loaded = script
        guard let context = ready() else { return Output(error: String(localized: "运行环境打不开")) }
        // An `App` component is drawn when nothing at the top level is.
        let program = "__bridge.load((()=>{const main=function(){main.app=null;\n\(script)\n;main.app=typeof App===\"function\"?App:null;};return main;})())"
        context.exception = nil
        return output(context.evaluateScript(program), in: context)
    }

    private func call(_ method: String, _ arguments: [Any]) -> Output? {
        guard let context, let bridge = context.objectForKeyedSubscript("__bridge") else { return nil }
        context.exception = nil
        return output(bridge.invokeMethod(method, withArguments: arguments), in: context)
    }

    private func ready() -> JSContext? {
        if let context { return context }
        guard let fresh = JSContext() else { return nil }
        fresh.exceptionHandler = { context, exception in context?.exception = exception }
        fresh.evaluateScript(LedgerAgentProgramRuntime.source)
        guard fresh.exception == nil else { return nil }
        fresh.objectForKeyedSubscript("__bridge")?.invokeMethod("setup", withArguments: [constants])
        context = fresh
        return fresh
    }

    private func output(_ value: JSValue?, in context: JSContext) -> Output {
        if let exception = context.exception {
            return Output(error: exception.objectForKeyedSubscript("message")?.toString() ?? exception.toString())
        }
        guard let text = value?.toString(),
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return Output() }
        return Output(visual: object["visual"] as? String, queries: object["queries"] as? [String] ?? [],
                      error: object["error"] as? String, ask: object["ask"] as? String, open: object["open"] as? String)
    }
}

/// A program on screen: what it last drew, its queries and its taps.
@MainActor
final class LedgerAgentProgram: ObservableObject {
    @Published private(set) var visual: LedgerAgentVisual?
    /// Why a finished program could not draw.
    @Published private(set) var failure: String?

    private var runQuery: (@MainActor (String) async throws -> BQLResult)?
    private var onAsk: ((String) -> Void)?
    private var onOpen: ((URL) -> Void)?
    /// Queries asked for before the page gave a way to run them.
    private var early: [String] = []

    private let ledger: String
    private let engine: LedgerAgentProgramEngine
    private var source: LedgerAgentProgramSource?
    private var next: LedgerAgentProgramSource?
    private var loading = false
    private var asked: Set<String> = []
    /// Values waiting to be sent, the newest for each control: a slider
    /// dragged faster than the program draws skips the steps between.
    private var events: [(handler: String, value: Double, isTap: Bool)] = []
    private var sending = false

    init(ledger: String = "", today: String, currency: String) {
        self.ledger = ledger
        engine = LedgerAgentProgramEngine(today: today, currency: currency)
    }

    // MARK: Kept programs

    /// Programs recently on screen, newest last, so a slider stays where it
    /// was left when its row scrolls away or the reply finishes.
    private static var kept: [LedgerAgentProgram] = []
    static let maximumKept = 8

    /// The program for `source`: the one already running it, or the one that
    /// has its beginning, or a new one.
    /// Only within one ledger: a program holds what its queries read.
    static func program(for source: LedgerAgentProgramSource, ledger: String, today: String, currency: String) -> LedgerAgentProgram {
        let found = kept.lastIndex { $0.ledger == ledger && $0.source == source }
            ?? kept.lastIndex { program in
                guard program.ledger == ledger, let known = program.source, !known.complete, !known.code.isEmpty else { return false }
                return source.code.hasPrefix(known.code)
            }
        let program = found.map { kept.remove(at: $0) } ?? LedgerAgentProgram(ledger: ledger, today: today, currency: currency)
        kept.append(program)
        if kept.count > maximumKept { kept.removeFirst() }
        program.show(source)
        return program
    }

    func show(_ source: LedgerAgentProgramSource) {
        guard source != self.source else { return }
        self.source = source
        next = source
        guard !loading else { return }
        loading = true
        Task {
            while let wanted = next {
                next = nil
                take(await engine.load(wanted))
            }
            loading = false
        }
    }

    /// The page's way to the ledger, the conversation and other pages.
    func connect(run: @escaping @MainActor (String) async throws -> BQLResult, ask: @escaping (String) -> Void,
                 open: @escaping (URL) -> Void) {
        runQuery = run
        onAsk = ask
        onOpen = open
        let queries = early
        early = []
        queries.forEach(self.run)
    }

    // MARK: Taps

    func send(_ handler: String, _ value: Double, isTap: Bool = false) {
        if !isTap { events.removeAll { $0.handler == handler } }
        events.append((handler, value, isTap))
        guard !sending else { return }
        sending = true
        Task {
            while !events.isEmpty {
                let event = events.removeFirst()
                let output = await engine.send(event.handler, event.value)
                take(output)
                // Only a button may leave the page or ask something.
                guard event.isTap, let output else { continue }
                if let question = output.ask?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty {
                    onAsk?(String(question.prefix(LedgerAgentVisual.Action.maximumQuestion)))
                } else if let url = LedgerAgentVisual.ledgerLink(output.open) {
                    onOpen?(url)
                }
            }
            sending = false
        }
    }

    // MARK: Drawing

    private func take(_ output: LedgerAgentProgramEngine.Output?) {
        guard let output else { return }
        for query in output.queries where asked.insert(query).inserted { run(query) }
        // What is on screen stays until the data for the next drawing is in.
        guard output.queries.isEmpty else { return }
        if let json = output.visual, output.error == nil, let drawn = LedgerAgentVisual(json: json, logging: source?.complete == true) {
            if visual != drawn { visual = drawn }
            if failure != nil { failure = nil }
        } else if source?.complete == true {
            failure = output.error ?? String(localized: "没有画出任何内容")
        }
    }

    private func run(_ query: String) {
        guard let runQuery else {
            early.append(query)
            return
        }
        Task {
            var json: String?, message: String?
            do {
                guard LedgerAgentArtifactHTML.allows(query: query) else {
                    throw LedgerAgentLiveVisual.LiveError(String(localized: "只能用 SELECT、BALANCES 或 JOURNAL 查询"))
                }
                let reply = LedgerAgentArtifactHTML.reply(try await runQuery(query))
                json = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
            } catch {
                message = error.localizedDescription
            }
            take(await engine.answer(query: query, json: json, error: message))
        }
    }
}
