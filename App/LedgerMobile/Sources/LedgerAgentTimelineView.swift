#if os(iOS)
import SwiftUI

/// Stops the chat following a running turn. Opening a tool group, a row or
/// a reasoning block calls it, so what opened stays under the reader's
/// finger instead of being pushed up by the page tracking the reply.
struct LedgerAgentFollowPause: Sendable {
    let pause: @MainActor @Sendable () -> Void
}

private struct LedgerAgentFollowPauseKey: EnvironmentKey {
    static let defaultValue: LedgerAgentFollowPause? = nil
}

extension EnvironmentValues {
    var ledgerAgentFollowPause: LedgerAgentFollowPause? {
        get { self[LedgerAgentFollowPauseKey.self] }
        set { self[LedgerAgentFollowPauseKey.self] = newValue }
    }
}

/// Fades a streaming block's new text in, a glyph at a time, as FlowDown's
/// replies do (`LedgerAgentRevealStore` keeps when each glyph appeared).
/// iOS 18 draws it through a `TextRenderer`; before that, under Reduce
/// Motion, in UI test runs, or once the reply is saved, text simply shows.
struct LedgerAgentRevealText: ViewModifier {
    let text: String
    let active: Bool
    @State private var store = LedgerAgentRevealStore()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            if active && !reduceMotion && LedgerMotion.allowsAmbientMotion {
                let now = Date.timeIntervalSinceReferenceDate
                let _ = store.note(text, now: now)
                // Ticks only while something may still be fading.
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: store.isSettled(now: now))) { context in
                    content.textRenderer(LedgerAgentRevealRenderer(store: store,
                                                                   tick: context.date.timeIntervalSinceReferenceDate))
                }
            } else {
                content
            }
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct LedgerAgentRevealRenderer: TextRenderer {
    let store: LedgerAgentRevealStore
    /// The frame being drawn; a new one redraws the fade.
    let tick: TimeInterval

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var glyphs = 0
        for line in layout {
            for run in line { glyphs += run.count }
        }
        let now = Date.timeIntervalSinceReferenceDate
        let appeared = store.appearances(glyphs: glyphs, now: now)
        func opacity(_ index: Int) -> Double {
            index < appeared.count ? LedgerAgentRevealStore.opacity(appeared: appeared[index], now: now) : 1
        }
        var index = 0
        for line in layout {
            for run in line {
                // Times grow along the text: a run whose last glyph is whole
                // is whole, and is drawn in one go.
                if run.isEmpty || opacity(index + run.count - 1) >= 1 {
                    context.draw(run)
                    index += run.count
                    continue
                }
                for glyph in run {
                    let alpha = opacity(index)
                    index += 1
                    if alpha >= 1 {
                        context.draw(glyph)
                    } else if alpha > 0 {
                        var faded = context
                        faded.opacity = alpha
                        faded.draw(glyph)
                    }
                }
            }
        }
    }
}

/// A row on a round's rail: one step, a run of the same call merged, or the
/// earlier steps behind one row.
enum LedgerAgentRailItem: Identifiable, Equatable {
    case step(Int)
    case group([Int])
    case earlier(Int)

    /// How many rows a long round shows before the rest go behind 前面还有.
    static let latest = 4
    /// A run this long of one call, none failed, is one row.
    static let mergesFrom = 3

    var id: String {
        switch self {
        case let .step(index): "s\(index)"
        case let .group(members): "s\(members.first ?? 0)"
        case .earlier: "earlier"
        }
    }

    /// Steps in order, with each run of `mergesFrom` or more calls of one
    /// tool, none failed, merged. A thought between them breaks the run, and
    /// so does a failure, which keeps its own row and its red.
    static func merged(_ indices: [Int], steps: [LedgerAgentStepRecord]) -> [Self] {
        var items: [Self] = []
        var run: [Int] = []
        func flush() {
            if run.count >= mergesFrom {
                items.append(.group(run))
            } else {
                items.append(contentsOf: run.map(Self.step))
            }
            run = []
        }
        for index in indices {
            guard let call = steps[index].call, !call.isError else {
                flush()
                items.append(.step(index))
                continue
            }
            if let first = run.first, steps[first].call?.name != call.name { flush() }
            run.append(index)
        }
        flush()
        return items
    }
}

/// A run of one call merged on the rail: their time together.
enum LedgerAgentToolGroupRow {
    static func total(_ calls: [LedgerAgentToolCall]) -> String? {
        let milliseconds = calls.compactMap(\.durationMs).reduce(0, +)
        guard milliseconds > 0 else { return nil }
        return LedgerAgentToolRow.duration(milliseconds: milliseconds)
    }
}

/// The rail a round's steps hang on: a column for each step's node, the line
/// through their centres, and the gap to the step.
enum LedgerAgentRail {
    /// The node column's width, and a tool glyph's side.
    static let node: CGFloat = 16
    /// A step's first line.
    static let line: CGFloat = 22
    static let gap: CGFloat = 8
}

/// What a tool call on a round's rail says about itself.
enum LedgerAgentToolRow {
    /// What the call was about, on its line: the range, term or path, else
    /// the first line of its BQL.
    static func about(_ call: LedgerAgentToolCall) -> String? {
        if let detail = call.detail { return detail }
        guard let source = nonEmpty(call.source) else { return nil }
        return source.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// What came back: the error for a failed call, else the start of the
    /// result.
    static func result(_ call: LedgerAgentToolCall) -> (text: String, isError: Bool)? {
        if call.isError, let error = nonEmpty(call.errorText) { return (text: error, isError: true) }
        guard let preview = nonEmpty(call.preview) else { return nil }
        return (text: preview, isError: false)
    }

    static func hasDetails(_ call: LedgerAgentToolCall) -> Bool {
        call.source != nil || call.argumentsText != nil || nonEmpty(call.preview) != nil || nonEmpty(call.errorText) != nil
    }

    static func duration(_ call: LedgerAgentToolCall) -> String? {
        guard let milliseconds = call.durationMs, milliseconds > 0 else { return nil }
        return duration(milliseconds: milliseconds)
    }

    static func duration(milliseconds: Int) -> String {
        if milliseconds < 1000 { return String(localized: "\(milliseconds) 毫秒") }
        let seconds = (Double(milliseconds) / 1000).formatted(.number.precision(.fractionLength(1)))
        return String(localized: "\(seconds) 秒")
    }

    static func accessibilityLabel(_ call: LedgerAgentToolCall, isRunning: Bool) -> String {
        let state = isRunning ? String(localized: "进行中")
            : call.interrupted == true ? String(localized: "已停止")
            : call.isError ? String(localized: "失败") : String(localized: "完成")
        return [call.title, state, duration(call)].compactMap { $0 }.joined(separator: "，")
    }

    static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// Reply text through the same Markdown blocks as a finished answer. While
/// it streams, a chart or visual still being written draws what it can and a
/// placeholder for the rest.
struct LedgerAgentStreamingReply: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.streaming == rhs.streaming && lhs.reveals == rhs.reveals
    }

    let text: String
    var streaming = true
    /// New text fades in (`LedgerAgentRevealText`): the live turn's text,
    /// never a saved answer's.
    var reveals = false
    var onAsk: (String) -> Void = { _ in }

    var body: some View {
        ForEach(Array(LedgerAgentReplyText.segments(text, ending: streaming ? .streaming : .finished).enumerated()), id: \.offset) { _, segment in
            // A paragraph already written is left alone while the next one
            // streams in.
            LedgerAgentReplyBlock(segment: segment, revealsNewText: reveals, onAsk: onAsk)
                .equatable()
        }
    }
}

/// How full the model's context is, as a small ring beside the model chips;
/// a tap says how many tokens of how many.
struct LedgerAgentContextMeter: View {
    let usage: LedgerAgentUsage
    @State private var detailPresented = false

    /// From here on the meter warns that the conversation is nearly full.
    static let warningPercent = 80

    var body: some View {
        if let fraction = usage.fraction {
            let percent = Int((fraction * 100).rounded())
            // From the percent shown, so "80%" is never drawn in the calm tint.
            let tint = percent >= Self.warningPercent ? LedgerAgentPalette.expense : LedgerAgentPalette.meta
            Button { detailPresented = true } label: {
                HStack(spacing: 4) {
                    ZStack {
                        Circle().stroke(LedgerAgentPalette.meta.opacity(0.2), lineWidth: 2)
                        Circle().trim(from: 0, to: fraction)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 12, height: 12)
                    Text(verbatim: "\(percent)%").balancedMono(size: 11).foregroundStyle(tint)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "上下文已用 \(percent)%"))
            .accessibilityIdentifier("ledger-agent-context-meter")
            .popover(isPresented: $detailPresented) {
                Text("上下文已用 \(percent)% · \(usage.contextTokens.formatted()) / \(usage.contextWindow.formatted()) tokens")
                    .balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }
}
#endif
