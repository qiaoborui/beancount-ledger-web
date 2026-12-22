#if os(iOS)
import SwiftUI

/// Draws a `visual-jsx` program with the app's own blocks and controls.
struct LedgerAgentProgramView: View {
    let source: LedgerAgentProgramSource
    var onAsk: (String) -> Void = { _ in }
    @EnvironmentObject private var session: LedgerSession

    var body: some View {
        LedgerAgentProgramContent(
            program: .program(for: source, ledger: session.agentProgramLedger, today: LedgerDateRange.today(now: session.now),
                              currency: session.ledger?.valuationCurrency ?? "CNY"),
            source: source, session: session, onAsk: onAsk)
    }
}

private struct LedgerAgentProgramContent: View {
    @ObservedObject var program: LedgerAgentProgram
    let source: LedgerAgentProgramSource
    let session: LedgerSession
    let onAsk: (String) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let visual = program.visual {
                LedgerAgentVisualView(visual: visual, onAsk: onAsk)
                    .environment(\.ledgerAgentProgram, program)
            }
            if let failure = program.failure {
                VStack(alignment: .leading, spacing: 8) {
                    Text("这个互动组件没能画出来：\(failure)")
                        .balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
                    Button("让 Pilot 修一下") { onAsk(String(localized: "刚才的互动组件没能画出来：\(failure)。请修正后重新写一遍。")) }
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(LedgerAgentPalette.ink)
                        .frame(minHeight: 36)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ledger-agent-program-failure")
            } else if program.visual == nil {
                LedgerAgentVisualPlaceholder(title: nil)
            }
        }
        .onChange(of: ObjectIdentifier(program), initial: true) { connect() }
    }

    private func connect() {
        program.connect(run: { [weak session] query in
            guard let session else { throw LedgerAgentLiveVisual.LiveError(String(localized: "账本不可用")) }
            return try await session.runBQL(query: query)
        }, ask: onAsk, open: { openURL($0) })
    }
}

private struct LedgerAgentProgramKey: EnvironmentKey {
    static let defaultValue: LedgerAgentProgram? = nil
}

extension EnvironmentValues {
    /// The program whose controls are being drawn.
    var ledgerAgentProgram: LedgerAgentProgram? {
        get { self[LedgerAgentProgramKey.self] }
        set { self[LedgerAgentProgramKey.self] = newValue }
    }
}

/// A slider, stepper, switch, choice or button of a program. It moves with
/// the finger at once; the program's answer follows.
struct LedgerAgentControlView: View {
    let control: LedgerAgentVisual.Control
    @Environment(\.ledgerAgentProgram) private var program
    /// The value under the finger, until the finger lifts.
    @State private var dragged: Double?
    @State private var taps = 0

    var body: some View {
        content
            .tint(LedgerAgentPalette.ink)
            .accessibilityIdentifier("ledger-agent-control")
    }

    @ViewBuilder private var content: some View {
        switch control.kind {
        case let .slider(range, step):
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 8)
                    Text(verbatim: shown(dragged ?? control.value))
                        .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                }
                .accessibilityHidden(true)
                Slider(value: Binding(get: { dragged ?? control.value }, set: { raw in
                    // Rounded here: given a step, the system draws a tick
                    // for each, thousands of them over a wide range.
                    let steps = ((raw - range.lowerBound) / step).rounded()
                    let value = min(range.lowerBound + steps * step, range.upperBound)
                    guard value != dragged else { return }
                    dragged = value
                    program?.send(control.handler, value)
                }), in: range) { Text(verbatim: control.label ?? "") } onEditingChanged: { editing in
                    if !editing { dragged = nil }
                }
                .accessibilityValue(Text(verbatim: shown(control.value)))
            }
        case let .stepper(range, step):
            Stepper(value: Binding(get: { control.value }, set: { program?.send(control.handler, $0) }), in: range, step: step) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 8)
                    Text(verbatim: shown(control.value))
                        .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                }
            }
        case .toggle:
            Toggle(isOn: Binding(get: { control.value != 0 }, set: { program?.send(control.handler, $0 ? 1 : 0) })) { title }
        case let .picker(options):
            VStack(alignment: .leading, spacing: 8) {
                title
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                            let selected = Double(index) == control.value
                            Button { program?.send(control.handler, Double(index)) } label: {
                                BalancedMark(title: option, selected: selected, size: LedgerType.body)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
        case .button:
            Button {
                taps += 1
                program?.send(control.handler, 0, isTap: true)
            } label: {
                Text(verbatim: control.label ?? "").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .overlay { RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).stroke(LedgerAgentPalette.ruleStrong, lineWidth: 1) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: taps)
        }
    }

    @ViewBuilder private var title: some View {
        if let label = control.label {
            Text(verbatim: label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
        }
    }

    private func shown(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...2)))
        guard let unit = control.unit, !unit.isEmpty else { return number }
        return unit == "%" ? number + unit : "\(number) \(unit)"
    }
}
#endif
