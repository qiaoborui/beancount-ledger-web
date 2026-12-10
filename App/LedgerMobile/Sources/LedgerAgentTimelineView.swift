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

/// The steps behind an answer laid out as FlowDown does, nothing folded
/// away: each run of reasoning and calls is a round under its own dim title
/// (`思考了 3 秒 · 读取了账本 2 次`), with every thought written out and
/// every call on a line of its own, and the text the model wrote between
/// rounds stands between them. The answer itself is drawn after this by
/// `LedgerAgentAnswer`.
struct LedgerAgentStepTimeline: View {
    let steps: [LedgerAgentStepRecord]
    /// How long the turn ran; nil in saves from before it was kept.
    var duration: TimeInterval? = nil
    var onAsk: (String) -> Void = { _ in }

    var body: some View {
        ForEach(LedgerAgentRound.blocks(steps)) { block in
            switch block {
            case let .round(indices):
                LedgerAgentRoundView(steps: steps, indices: indices)
            case let .text(index):
                LedgerAgentStreamingReply(text: steps[index].text, streaming: false, onAsk: onAsk)
            }
        }
    }
}

/// The running turn as it streams in, in the same rounds a saved answer
/// shows: the round under way has its title shimmer (`正在思考…`,
/// `正在执行工具…`), each new step and block fades in, thoughts and the
/// reply write on a glyph at a time, and a finished round's title settles
/// into what it did.
struct LedgerAgentLiveTimeline: View {
    let turn: LedgerAgentLiveTurn
    let since: Date
    /// When the stream last sent anything.
    let quietSince: Date
    /// Where 豆豆 stands at the live edge; nil draws the turn without it.
    var mascots: LedgerAgentMascotDock? = nil
    /// The page is following the reply.
    var following = false
    /// The tallest the streamed turn has been.
    @State private var turnHeight: CGFloat = 0

    /// A stream quiet this long gets the hint to stop and send again.
    static let slowAfter: TimeInterval = 45

    var body: some View {
        // The reply keeps its place by its step's index as rounds follow it.
        let blocks = LedgerAgentRound.blocks(turn.steps, includesAnswer: true)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(blocks) { block in
                    Group {
                        switch block {
                        case let .round(indices):
                            // Equatable, like the text below: a frame of the
                            // stream redraws the block being written, not the
                            // rounds and text it already finished.
                            LedgerAgentRoundView(steps: turn.steps, indices: indices, running: turn.running,
                                                 isActive: block.id == blocks.last?.id, reveals: true)
                                .equatable()
                        case let .text(index):
                            LedgerAgentStreamingReply(text: turn.steps[index].text,
                                                      streaming: index == turn.steps.indices.last, reveals: true)
                                .equatable()
                        }
                    }
                    // Only the new block's opacity animates; nothing moves,
                    // so the page following the reply never races a slide.
                    .modifier(LedgerAgentFadeIn())
                }
            }
            // Streamed text only grows, but its Markdown does not (a table's
            // rows read as prose until the rule under the header arrives),
            // so the turn can come out a few points shorter. The page at the
            // bottom would drop by that much and be pushed back up on the
            // next frame; the turn keeps the tallest height it reached.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height > turnHeight { turnHeight = height }
            }
            .frame(minHeight: turnHeight, alignment: .top)
            if turn.compacting {
                Text("正在压缩较早的对话…").balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity)
            }
            footer
        }
        .accessibilityIdentifier("ledger-agent-live")
    }

    /// The same hints as before the stream began: the page can be left, and
    /// a stream gone quiet can be stopped and sent again.
    private var footer: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let slow = context.date.timeIntervalSince(quietSince) >= Self.slowAfter
            // Both hints are laid out and one is shown, so the longer slow
            // hint wrapping cannot grow the page and then shrink it.
            // 豆豆 at the start of the hint, at the live edge: thinking while
            // the model writes, the magnifier while a tool runs.
            HStack(alignment: .center, spacing: 6) {
                if let mascots {
                    LedgerAgentMascotSlot(dock: mascots, place: .live,
                                          state: turn.running.isEmpty ? .thinking : .tool)
                        .padding(.leading, -5)
                }
                ZStack(alignment: .topLeading) {
                    Text(Self.leaveHint).opacity(slow ? 0 : 1)
                    Text(Self.slowHint).opacity(slow ? 1 : 0)
                }
            }
            .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在回答")
            .accessibilityValue([activity, slow ? Self.slowHint : Self.leaveHint].compactMap { $0 }.joined(separator: "，"))
        }
        .accessibilityIdentifier("ledger-agent-running")
    }

    private var activity: String? { turn.activity?.text }

    private static var leaveHint: String { String(localized: "可以离开这一页或切到后台，答完会通知你") }
    private static var slowHint: String { String(localized: "模型这一步比较慢。网络不好时可以点停止，再发一次。") }
}

/// One round of an answer: its title, then each thought in full and each
/// call on its line. How much is open follows 助手设置 › 显示; tapping the
/// title flips it for this round.
struct LedgerAgentRoundView: View, Equatable {
    /// What the round draws: its own steps, which of them run, and whether
    /// the turn is at work on it. The rest of the turn's steps do not count.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.indices == rhs.indices && lhs.isActive == rhs.isActive && lhs.reveals == rhs.reveals
            && lhs.indices.allSatisfy { index in
                lhs.steps.indices.contains(index) && rhs.steps.indices.contains(index)
                    && lhs.steps[index] == rhs.steps[index]
                    && lhs.running.contains(index) == rhs.running.contains(index)
            }
    }

    let steps: [LedgerAgentStepRecord]
    let indices: [Int]
    /// Calls still running, by step index.
    var running: Set<Int> = []
    /// The live turn is at work on this round.
    var isActive = false
    /// Thoughts write on a glyph at a time (the live turn).
    var reveals = false
    @AppStorage(LedgerAgentStepsDisplay.storageKey) private var display = LedgerAgentStepsDisplay.standard
    @State private var toggled = false
    @Environment(\.ledgerAgentFollowPause) private var followPause

    @State private var showsEarlier = false

    /// Folded, a round is its title. The standard setting folds a round once
    /// it is done, so a long look-up leaves the answer near its question.
    private var collapsed: Bool {
        let folds = display == .folded || (display == .thoughtsFolded && !isActive)
        return folds != toggled
    }

    /// The rail's rows: runs of the same call merged (unless everything is
    /// to be shown), then only the latest few, the rest behind one row.
    private var shownItems: [LedgerAgentRailItem] {
        let full = display == .expanded
        let items = full ? indices.map(LedgerAgentRailItem.step) : LedgerAgentRailItem.merged(indices, steps: steps)
        let hidden = items.count - LedgerAgentRailItem.latest
        guard !full, !showsEarlier, hidden >= 2 else { return items }
        return [.earlier(hidden)] + items.suffix(LedgerAgentRailItem.latest)
    }

    private func earlierRow(_ count: Int) -> some View {
        Button {
            followPause?.pause()
            withLedgerAnimation(LedgerMotion.disclose) { showsEarlier = true }
        } label: {
            HStack(spacing: LedgerAgentRail.gap) {
                Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(LedgerAgentPalette.meta)
                    .frame(width: LedgerAgentRail.node, height: LedgerAgentRail.line)
                    .background(LedgerAgentPalette.page)
                    .accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text("前面还有 \(count) 步").balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.meta)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LedgerAgentPalette.meta)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: LedgerAgentRail.line, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ledger-agent-earlier-steps")
    }

    /// The distinct glyphs of the round's tools, at most four, in order.
    private var symbols: [String] {
        var seen: [String] = []
        for index in indices {
            guard let symbol = steps[index].call?.symbol, !seen.contains(symbol) else { continue }
            seen.append(symbol)
            if seen.count == 4 { break }
        }
        return seen
    }

    private var title: String {
        LedgerAgentRound.title(steps, indices, isActive: isActive,
                               runningTool: isActive && indices.contains { running.contains($0) })
    }

    /// Whether opening the round shows anything: a tool call, or a thought
    /// with words (or one kept encrypted). A thought the model sent empty
    /// has nothing under its title, so the title is not a button, and
    /// tapping it no longer opens a blank strip that flashes and folds.
    private var hasContent: Bool {
        indices.contains { index in
            guard steps.indices.contains(index) else { return false }
            let step = steps[index]
            return step.call != nil || step.redacted
                || !step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasContent {
                Button {
                    followPause?.pause()
                    withLedgerAnimation(LedgerMotion.disclose) { toggled.toggle() }
                } label: { header }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(collapsed ? "已收起" : "已展开")
                .accessibilityIdentifier("ledger-agent-process")
            } else {
                header
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("ledger-agent-process")
            }
            if hasContent { fold }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(title).balancedFont(size: 15).foregroundStyle(LedgerAgentPalette.meta)
                .lineLimit(1).truncationMode(.tail)
                // `正在思考…` settling into `思考了 2 秒` crossfades.
                .contentTransition(.opacity)
                .ledgerAnimation(LedgerMotion.swap, value: title)
                .modifier(LedgerAgentShimmer(active: isActive))
            // Folded, the round still says what it looked at: the
            // glyphs of the tools it used, overlapped.
            if collapsed, !symbols.isEmpty {
                HStack(spacing: -4) {
                    ForEach(symbols, id: \.self) { symbol in
                        LedgerAgentToolGlyph(symbol: symbol, side: 15)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var fold: some View {
        LedgerAgentFold(open: !collapsed) {
            // The round's steps hang on one rail, in order: a thought is
            // a hollow dot, a tool call its glyph, so what it thought and
            // what it looked up read apart at a glance.
            // Each step draws its own piece of the rail, so the line moves
            // with its rows as a step opens, folds or fades in; one line
            // behind them all animated apart from them and bounced.
            let items = shownItems
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    Group {
                        switch item {
                        case let .step(index):
                            if let call = steps[index].call {
                                LedgerAgentToolRow(call: call, isRunning: running.contains(index))
                            } else {
                                HStack(alignment: .top, spacing: LedgerAgentRail.gap) {
                                    LedgerAgentRail.dot(active: isActive && index == indices.last)
                                    LedgerAgentThought(step: steps[index], reveals: reveals,
                                                       folded: display != .expanded)
                                }
                            }
                        case let .group(members):
                            LedgerAgentToolGroupRow(calls: members.compactMap { steps[$0].call },
                                                    isRunning: members.contains { running.contains($0) })
                        case let .earlier(count):
                            earlierRow(count)
                        }
                    }
                    .padding(.vertical, 1)
                    .background(alignment: .topLeading) {
                        LedgerAgentRail.segment(first: item.id == items.first?.id, last: item.id == items.last?.id)
                    }
                    .modifier(LedgerAgentFadeIn(active: reveals))
                }
            }
            .padding(.top, 6)
        }
    }
}

/// Opens and folds like a drawer: its content stays laid out at full height
/// and a clip grows or shrinks over it, so nothing crossfades and nothing
/// below slides through text that is still fading. Folded, it keeps the
/// height of `folded` (nothing by default) and shows the content's top, or
/// its bottom when `fromBottom`, which is how a thought keeps its latest line.
struct LedgerAgentFold<Content: View, Folded: View>: View {
    let open: Bool
    var fromBottom = false
    let folded: Folded
    let content: Content

    init(open: Bool, fromBottom: Bool = false, @ViewBuilder folded: () -> Folded,
         @ViewBuilder content: () -> Content) {
        self.open = open
        self.fromBottom = fromBottom
        self.folded = folded()
        self.content = content()
    }

    var body: some View {
        LedgerAgentFoldLayout(progress: open ? 1 : 0, fromBottom: fromBottom) {
            folded.hidden()
            content
        }
        .clipped()
        // A folded drawer's content is out of sight, so out of reach too; a
        // thought's tap to open is on the row around it.
        .allowsHitTesting(open)
        .accessibilityHidden(!open)
    }
}

extension LedgerAgentFold where Folded == EmptyView {
    init(open: Bool, @ViewBuilder content: () -> Content) {
        self.init(open: open, folded: { EmptyView() }, content: content)
    }
}

/// The fold's height, animated between the folded size (its first subview,
/// when it has two) and the content's full height (its last).
struct LedgerAgentFoldLayout: Layout {
    var progress: CGFloat
    var fromBottom: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.last else { return .zero }
        let width = proposal.width
        let full = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let folded = subviews.count > 1 ? subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height : 0
        let height = folded + (max(full.height, folded) - folded) * min(max(progress, 0), 1)
        return CGSize(width: width ?? full.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.last else { return }
        let full = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let y = fromBottom ? bounds.maxY - full.height : bounds.minY
        content.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                      proposal: ProposedViewSize(width: bounds.width, height: full.height))
        if subviews.count > 1 {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// Fades a block or a step in as it first appears in a streaming turn,
/// without animating its arrival. An opacity transition carrying its own
/// animation made the insertion an animated change: the rows under it slid
/// to their new places, and the list cell, sized by its hosting
/// configuration, grew over the same 0.3 s while the list had already moved
/// to the new end, so each new paragraph or tool call made the reply jump
/// and settle. Here the block takes its place at once and only its own
/// opacity changes, in a transaction of its own.
struct LedgerAgentFadeIn: ViewModifier {
    var active = true
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(!active || shown ? 1 : 0)
            .onAppear {
                guard active, !shown else { return }
                withLedgerAnimation(LedgerMotion.swap) { shown = true }
            }
    }
}

/// A reasoning block written out in full, dim and small, as FlowDown lists
/// a thought under its round. Folded, it keeps to its latest line, which
/// changes as the model thinks on, and a tap opens the rest.
struct LedgerAgentThought: View {
    let step: LedgerAgentStepRecord
    var reveals = false
    var folded = false
    @State private var open = false
    @Environment(\.ledgerAgentFollowPause) private var followPause

    var body: some View {
        let text = step.redacted ? String(localized: "（模型的思考内容已加密）")
            : step.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            let full = Text(text).balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.meta)
                .lineSpacing(3)
                .textSelection(.enabled)
                .modifier(LedgerAgentRevealText(text: text, active: reveals && !folded))
                .frame(maxWidth: .infinity, alignment: .leading)
            if folded {
                // Folded, the whole thought sits under a one-line clip; opened,
                // the clip grows down and its first line stays put. One text
                // in both, so opening never crossfades two. While the model
                // is still writing it, the clip keeps to its latest line.
                HStack(alignment: .top, spacing: 4) {
                    LedgerAgentFold(open: open, fromBottom: reveals) {
                        Text(verbatim: "A").balancedFont(size: 13)
                    } content: {
                        full
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LedgerAgentPalette.meta)
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .frame(height: 17)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    followPause?.pause()
                    withLedgerAnimation(LedgerMotion.disclose) { open.toggle() }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityHint(open ? "收起思考" : "展开思考")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("ledger-agent-thinking")
            } else {
                full.accessibilityIdentifier("ledger-agent-thinking")
            }
        }
    }
}

/// A band of light sweeping across a line whose work is under way, as
/// FlowDown's thinking title does: the text rests a little dimmed and the
/// band brightens it as it passes, sized to the text rather than the row so
/// it never spends most of its sweep on empty space. Off under Reduce
/// Motion and in UI test runs, where the line simply stays as it is.
private struct LedgerAgentShimmer: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let period: TimeInterval = 1.6

    @ViewBuilder func body(content: Content) -> some View {
        if active && !reduceMotion && LedgerMotion.allowsAmbientMotion {
            content.mask {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: Self.period) / Self.period
                    GeometryReader { proxy in
                        let band = max(proxy.size.width * 0.45, 48)
                        ZStack(alignment: .leading) {
                            Color.black.opacity(0.5)
                            LinearGradient(colors: [.black.opacity(0), .black, .black.opacity(0)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: band)
                                .offset(x: -band + CGFloat(phase) * (proxy.size.width + band))
                        }
                    }
                }
            }
        } else {
            content
        }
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

/// A run of one call merged on the rail: 读取文件 × 5, the first one's subject
/// and 等, their time together. Opened, each call on its own line.
struct LedgerAgentToolGroupRow: View {
    let calls: [LedgerAgentToolCall]
    var isRunning = false
    @State private var open = false
    @Environment(\.ledgerAgentFollowPause) private var followPause

    var body: some View {
        if let first = calls.first {
            HStack(alignment: .top, spacing: LedgerAgentRail.gap) {
                LedgerAgentToolGlyph(symbol: first.symbol,
                                     tint: isRunning ? LedgerAgentPalette.ink : LedgerAgentPalette.secondary)
                    .frame(height: LedgerAgentRail.line)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        followPause?.pause()
                        withLedgerAnimation(LedgerMotion.disclose) { open.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            HStack(spacing: 6) {
                                (Text(first.label).fontWeight(.semibold).foregroundColor(LedgerAgentPalette.ink)
                                    + Text(verbatim: " × \(calls.count)").foregroundColor(LedgerAgentPalette.meta))
                                    .balancedFont(size: 13)
                                    .lineLimit(1)
                                    .layoutPriority(1)
                                if let about = first.detail {
                                    Text("\(about) 等").balancedMono(size: 11).foregroundStyle(LedgerAgentPalette.meta)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .modifier(LedgerAgentShimmer(active: isRunning))
                            Spacer(minLength: 4)
                            if isRunning {
                                ProgressView().controlSize(.mini).tint(LedgerAgentPalette.meta)
                            } else if let total = Self.total(calls) {
                                Text(total).balancedMono(size: 10.5).foregroundStyle(LedgerAgentPalette.meta.opacity(0.75))
                            }
                        }
                        .frame(minHeight: LedgerAgentRail.line)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(String(localized: "\(first.label)，\(calls.count) 次"))
                    .accessibilityValue(open ? "已展开" : "已收起")
                    .accessibilityIdentifier("ledger-agent-tool-group")
                    LedgerAgentFold(open: open) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                                HStack(spacing: 6) {
                                    Text(call.detail ?? call.label).balancedMono(size: 11)
                                        .foregroundStyle(LedgerAgentPalette.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if let time = LedgerAgentToolRow.duration(call) {
                                        Text(time).balancedMono(size: 10.5)
                                            .foregroundStyle(LedgerAgentPalette.meta.opacity(0.75))
                                    }
                                }
                            }
                        }
                        .padding(.top, 3).padding(.bottom, 4)
                    }
                }
            }
        }
    }

    private static func total(_ calls: [LedgerAgentToolCall]) -> String? {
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

    /// A step's piece of the line: from its node's centre (the first step) or
    /// its top, to its node's centre (the last step) or its bottom.
    @ViewBuilder static func segment(first: Bool, last: Bool) -> some View {
        if !(first && last) {
            VStack(spacing: 0) {
                Color.clear.frame(height: first ? 1 + line / 2 : 0)
                if last {
                    Rectangle().fill(LedgerAgentPalette.rule).frame(width: 1, height: 1 + line / 2)
                } else {
                    Rectangle().fill(LedgerAgentPalette.rule).frame(width: 1).frame(maxHeight: .infinity)
                }
            }
            .frame(width: node)
            .accessibilityHidden(true)
        }
    }

    /// A thought's node: a small hollow dot, darker while it is being written.
    static func dot(active: Bool) -> some View {
        Circle()
            .strokeBorder(active ? LedgerAgentPalette.ink : LedgerAgentPalette.edge, lineWidth: 1.2)
            .background(Circle().fill(LedgerAgentPalette.page))
            .frame(width: 6, height: 6)
            .frame(width: node, height: line)
            .accessibilityHidden(true)
    }
}

/// A tool's glyph: its kind's symbol in a small rounded square.
struct LedgerAgentToolGlyph: View {
    let symbol: String
    var side: CGFloat = LedgerAgentRail.node
    var tint: Color = LedgerAgentPalette.secondary
    var fill: Color = LedgerAgentPalette.sunken

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.53, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous).fill(fill))
            // A ring of page around it, so the rail and its neighbours stop short.
            .padding(1.5)
            .background(RoundedRectangle(cornerRadius: side * 0.28 + 1.5, style: .continuous).fill(LedgerAgentPalette.page))
            .padding(-1.5)
    }
}

/// A tool call on a round's rail: its glyph, what it did in the ink, what it
/// was about in mono, and its state on the right (a spinner, its time, 失败,
/// 已停止). A failure shows its error's first line at once; a tap opens the
/// arguments and the start of the result.
struct LedgerAgentToolRow: View {
    let call: LedgerAgentToolCall
    var isRunning = false
    @State private var open = false
    @Environment(\.ledgerAgentFollowPause) private var followPause

    var body: some View {
        let details = !isRunning && Self.hasDetails(call)
        let failed = call.isError && call.interrupted != true
        HStack(alignment: .top, spacing: LedgerAgentRail.gap) {
            LedgerAgentToolGlyph(symbol: call.symbol,
                                 tint: failed ? LedgerAgentPalette.expense
                                     : isRunning ? LedgerAgentPalette.ink : LedgerAgentPalette.secondary,
                                 fill: failed ? LedgerAgentPalette.expense.opacity(0.14) : LedgerAgentPalette.sunken)
                .frame(height: LedgerAgentRail.line)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    followPause?.pause()
                    withLedgerAnimation(LedgerMotion.disclose) { open.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        // A call under way shimmers like 正在思考, its name
                        // and what it is about together.
                        HStack(spacing: 6) {
                            Text(call.label).balancedFont(size: 13, weight: .semibold)
                                .foregroundStyle(failed ? LedgerAgentPalette.expense : LedgerAgentPalette.ink)
                                .lineLimit(1)
                                .layoutPriority(1)
                            if let about = Self.about(call) {
                                Text(about).balancedMono(size: 11).foregroundStyle(LedgerAgentPalette.meta)
                                    .lineLimit(1).truncationMode(.tail)
                            }
                        }
                        .modifier(LedgerAgentShimmer(active: isRunning))
                        Spacer(minLength: 4)
                        status(failed: failed)
                    }
                    .frame(minHeight: LedgerAgentRail.line)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!details)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Self.accessibilityLabel(call, isRunning: isRunning))
                .accessibilityValue(details ? (open ? "已展开" : "已收起") : "")
                .accessibilityIdentifier("ledger-agent-tools")
                if failed, let error = Self.nonEmpty(call.errorText) {
                    LedgerAgentFold(open: !(open && details)) {
                        Text(error).balancedMono(size: 10.5).foregroundStyle(LedgerAgentPalette.expense)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(LedgerAgentPalette.expense.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .padding(.top, 5)
                    }
                }
                if details {
                    LedgerAgentFold(open: open) { self.details.padding(.top, 5) }
                }
            }
        }
    }

    @ViewBuilder private func status(failed: Bool) -> some View {
        if isRunning {
            ProgressView().controlSize(.mini).tint(LedgerAgentPalette.meta)
        } else if call.interrupted == true {
            Text("已停止").balancedMono(size: 10.5).foregroundStyle(LedgerAgentPalette.meta)
        } else if failed {
            Text("失败").balancedFont(size: 11, weight: .semibold).foregroundStyle(LedgerAgentPalette.expense)
        } else if let duration = Self.duration(call) {
            Text(duration).balancedMono(size: 10.5).foregroundStyle(LedgerAgentPalette.meta.opacity(0.75))
        }
    }

    /// What the call was about, on its line: the range, term or path, else
    /// the first line of its BQL.
    private static func about(_ call: LedgerAgentToolCall) -> String? {
        if let detail = call.detail { return detail }
        guard let source = nonEmpty(call.source) else { return nil }
        return source.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let source = call.source ?? call.argumentsText {
                card(title: call.source == nil ? "参数" : "查询", text: source, isError: false)
            }
            if let result = Self.result(call) {
                card(title: result.isError ? "错误" : "结果", text: result.text, isError: result.isError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
    }

    private func card(title: LocalizedStringKey, text: String, isError: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).balancedFont(size: 10.5, weight: .semibold).foregroundStyle(LedgerAgentPalette.meta)
            Text(text).balancedMono(size: 11)
                .foregroundStyle(isError ? LedgerAgentPalette.expense : LedgerAgentPalette.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(isError ? LedgerAgentPalette.expense.opacity(0.08) : LedgerAgentPalette.sunken,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// What came back: the error for a failed call, else the start of the
    /// result.
    private static func result(_ call: LedgerAgentToolCall) -> (text: String, isError: Bool)? {
        if call.isError, let error = nonEmpty(call.errorText) { return (text: error, isError: true) }
        guard let preview = nonEmpty(call.preview) else { return nil }
        return (text: preview, isError: false)
    }

    private static func hasDetails(_ call: LedgerAgentToolCall) -> Bool {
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

    private static func accessibilityLabel(_ call: LedgerAgentToolCall, isRunning: Bool) -> String {
        let state = isRunning ? String(localized: "进行中")
            : call.interrupted == true ? String(localized: "已停止")
            : call.isError ? String(localized: "失败") : String(localized: "完成")
        return [call.title, state, duration(call)].compactMap { $0 }.joined(separator: "，")
    }

    private static func nonEmpty(_ text: String?) -> String? {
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
