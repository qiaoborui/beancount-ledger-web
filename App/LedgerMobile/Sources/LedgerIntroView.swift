import SwiftUI

/// The first run's introduction, between the launch cover and the setup
/// conversation: four pages, each playing what the app does on a small
/// working picture of it (a sentence becoming a transaction, bills fanning
/// into a review queue, a month's spending drawing itself, amounts behind
/// Face ID). It shows once, only while there is no ledger on the device.
///
/// Pages change by blurring the old picture away while the new title comes
/// in character by character. Under 减弱动态效果 each picture shows its last
/// frame and pages cut.
struct LedgerIntroView: View {
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    struct Page {
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
    }

    static let pages: [Page] = [
        Page(title: "说一句，就记好", detail: "告诉 Pilot 你花了什么，它替你写成一笔规范的账。"),
        Page(title: "账单，一键导入", detail: "支付宝、微信和银行账单，逐条确认后才写入。"),
        Page(title: "看清钱去了哪", detail: "每月支出、分类和趋势，一页看完。"),
        Page(title: "账本只在你手里", detail: "纯文本 Beancount 存在本机，Face ID 解锁，同步由你决定。"),
    ]

    private var isLast: Bool { page == Self.pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: finish) {
                    HStack(spacing: 3) {
                        Text("跳过")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.meta)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isLast ? 0 : 1)
                .disabled(isLast)
                .accessibilityIdentifier("intro.skip")
            }
            .padding(.horizontal, 16)

            ZStack {
                demo(for: page)
                    .id(page)
                    .transition(.ledgerIntroBlur)
            }
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
            .accessibilityHidden(true)

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    LedgerIntroTitle(text: String(localized: Self.pages[page].title), animated: !reduceMotion)
                    Text(Self.pages[page].detail)
                        .balancedFont(size: LedgerType.body)
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(page)
                .transition(.asymmetric(insertion: .opacity, removal: .ledgerIntroBlur))
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: 420, minHeight: 132, alignment: .topLeading)
            .padding(.horizontal, 28)

            HStack(spacing: 6) {
                ForEach(Self.pages.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? BalancedPalette.ink : BalancedPalette.rule)
                        .frame(width: index == page ? 18 : 6, height: 6)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .accessibilityElement()
            .accessibilityLabel("第 \(page + 1) 页，共 \(Self.pages.count) 页")

            Button(action: advance) {
                Text(isLast ? "开始记账" : "继续")
                    .contentTransition(.opacity)
            }
            .buttonStyle(.balanced(.primary))
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .accessibilityIdentifier("intro.continue")
        }
        .background(BalancedPalette.page.ignoresSafeArea())
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < -40 { advance(finishing: false) }
                    if value.translation.width > 40, page > 0 { go(to: page - 1) }
                }
        )
        .sensoryFeedback(.selection, trigger: page)
    }

    private func advance() { advance(finishing: true) }

    private func advance(finishing: Bool) {
        if isLast {
            if finishing { finish() }
        } else {
            go(to: page + 1)
        }
    }

    private func go(to index: Int) {
        withLedgerAnimation(.smooth(duration: 0.5)) { page = index }
    }

    private func finish() { onFinish() }
}

// MARK: - Motion

/// Blurs away and back: the video-style page change. Paired with a slight
/// scale so the old picture recedes rather than only fading.
private struct LedgerIntroBlur: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 14 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.96 : 1)
    }
}

extension AnyTransition {
    static var ledgerIntroBlur: AnyTransition {
        .modifier(active: LedgerIntroBlur(active: true), identity: LedgerIntroBlur(active: false))
    }
}

/// A title that comes in character by character, the whole line sharpening
/// from a blur as the characters arrive.
private struct LedgerIntroTitle: View {
    let text: String
    let animated: Bool
    @State private var progress: CGFloat = 0

    var body: some View {
        LedgerIntroRevealText(text: text, progress: progress)
            .balancedFont(size: LedgerType.hero, weight: .semibold, relativeTo: .largeTitle)
            .blur(radius: 6 * (1 - progress))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .onAppear {
                guard animated else {
                    progress = 1
                    return
                }
                withAnimation(.easeOut(duration: 0.12 + 0.05 * Double(text.count)).delay(0.12)) {
                    progress = 1
                }
            }
    }
}

private struct LedgerIntroRevealText: View, @MainActor Animatable {
    let text: String
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let characters = Array(text)
        let count = CGFloat(max(characters.count, 1))
        // Each character fades over a window three characters wide, so the
        // reveal reads as a sweep instead of a stepped tick.
        let span: CGFloat = 3
        let head = progress * (count + span)
        return characters.enumerated().reduce(Text("")) { line, item in
            let alpha = min(max((head - CGFloat(item.offset)) / span, 0), 1)
            return line + Text(String(item.element)).foregroundColor(BalancedPalette.ink.opacity(alpha))
        }
    }
}

/// Steps a picture's script: `step` advances 1...count on the given delays.
/// Under 减弱动态效果 it lands on the last step at once.
private struct LedgerIntroScript: ViewModifier {
    @Binding var step: Int
    let delays: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.task {
            if reduceMotion {
                step = delays.count
                return
            }
            for (index, delay) in delays.enumerated() {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { step = index + 1 }
            }
        }
    }
}

private extension View {
    func introScript(_ step: Binding<Int>, delays: [Double]) -> some View {
        modifier(LedgerIntroScript(step: step, delays: delays))
    }
}

// MARK: - Pictures

extension LedgerIntroView {
    @ViewBuilder
    fileprivate func demo(for page: Int) -> some View {
        switch page {
        case 0: LedgerIntroRecordDemo()
        case 1: LedgerIntroImportDemo()
        case 2: LedgerIntroChartDemo()
        default: LedgerIntroPrivacyDemo()
        }
    }
}

/// A sentence typed to Pilot becomes a transaction, then its Beancount.
private struct LedgerIntroRecordDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed = 0
    @State private var step = 0
    private let sentence = Array("昨天打车 32")

    private var yesterday: String {
        let date = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LedgerMascotView(state: step >= 2 ? .success : (step == 1 ? .thinking : .idle), size: 56)
                // The launch cover's 豆豆 lands here on a first run
                // (`LedgerLaunchHandoff`), as it does on the setup greeting.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    LedgerLaunchHandoff.greetingMark = frame
                }
                .onDisappear { LedgerLaunchHandoff.greetingMark = nil }
                .opacity(LedgerLaunchHandoff.flight.landing ? 0 : 1)

            HStack(spacing: 10) {
                HStack(spacing: 1) {
                    Text(String(sentence.prefix(typed)))
                        .balancedFont(size: LedgerType.body)
                        .foregroundStyle(BalancedPalette.ink)
                    if step == 0 {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(BalancedPalette.ink)
                            .frame(width: 2, height: 20)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(BalancedPalette.onFill)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(typed == sentence.count ? BalancedPalette.fill : BalancedPalette.edge))
                    .scaleEffect(step == 1 ? 0.86 : 1)
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 48)
            .background(Capsule().stroke(BalancedPalette.rule, lineWidth: 1))

            if step >= 2 {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "car.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(BalancedPalette.ink)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(BalancedPalette.page))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("滴滴出行").balancedFont(size: LedgerType.body, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                            Text("交通 · 昨天").balancedFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.meta)
                        }
                        Spacer()
                        Text(verbatim: "-32.00")
                            .font(.system(size: LedgerType.body, weight: .semibold).monospacedDigit())
                            .foregroundStyle(BalancedPalette.ink)
                    }
                    if step >= 3 {
                        Rectangle().fill(BalancedPalette.rule).frame(height: 1)
                            .padding(.vertical, 12)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "\(yesterday) * \"滴滴出行\" \"打车\"")
                            Text(verbatim: "  Expenses:Transport:Taxi   32.00 CNY")
                            Text(verbatim: "  Assets:Alipay")
                        }
                        .balancedMono(size: LedgerType.tiny)
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).fill(BalancedPalette.sunken))
                .transition(.ledgerIntroBlur.combined(with: .offset(y: 16)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            if reduceMotion {
                typed = sentence.count
                step = 3
                return
            }
            do {
                // Long enough for the launch cover to land 豆豆 here first.
                try await Task.sleep(for: .seconds(1.1))
                for index in 1...sentence.count {
                    typed = index
                    try await Task.sleep(for: .seconds(0.09))
                }
                try await Task.sleep(for: .seconds(0.3))
                withAnimation(LedgerMotion.press) { step = 1 }
                try await Task.sleep(for: .seconds(0.55))
                withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) { step = 2 }
                try await Task.sleep(for: .seconds(0.7))
                withAnimation(.smooth(duration: 0.4)) { step = 3 }
            } catch {}
        }
    }
}

/// Three bills fan out, a count rolls up, two rows wait for review.
private struct LedgerIntroImportDemo: View {
    @State private var step = 0

    private struct Bill {
        let badge: String
        let name: LocalizedStringKey
        let kind: String
        let color: Color
    }

    private let bills = [
        Bill(badge: "支", name: "支付宝", kind: "CSV", color: Color(red: 0.09, green: 0.47, blue: 1)),
        Bill(badge: "微", name: "微信支付", kind: "XLSX", color: Color(red: 0.03, green: 0.76, blue: 0.38)),
        Bill(badge: "招", name: "招行信用卡", kind: "EML", color: Color(red: 0.82, green: 0.01, blue: 0.11)),
    ]

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                ForEach(bills.indices, id: \.self) { index in
                    card(bills[index])
                        .rotationEffect(.degrees(step >= 2 ? Double(index - 1) * 9 : Double(index - 1) * 2))
                        .offset(x: step >= 2 ? CGFloat(index - 1) * 86 : 0,
                                y: step >= 2 ? (index == 1 ? -8 : 10) : CGFloat(1 - index) * 6)
                        .zIndex(index == 1 ? 1 : 0)
                        .opacity(step >= 1 ? 1 : 0)
                        .scaleEffect(step >= 1 ? 1 : 0.9)
                }
            }
            .frame(height: 140)

            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill")
                Text("找到 \(step >= 3 ? 128 : 0) 条，待确认")
                    .contentTransition(.numericText(value: step >= 3 ? 128 : 0))
                    .monospacedDigit()
            }
            .balancedFont(size: LedgerType.body, weight: .medium)
            .foregroundStyle(BalancedPalette.ink)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule().fill(BalancedPalette.sunken))
            .opacity(step >= 3 ? 1 : 0)

            VStack(spacing: 8) {
                if step >= 4 {
                    row(name: "瑞幸咖啡", meta: "餐饮 · 支付宝", amount: "-18.00", color: BalancedPalette.ink)
                        .transition(.ledgerIntroBlur.combined(with: .offset(y: 10)))
                }
                if step >= 5 {
                    row(name: "工资", meta: "收入 · 招行", amount: "+12,000.00", color: BalancedPalette.income)
                        .transition(.ledgerIntroBlur.combined(with: .offset(y: 10)))
                }
            }
            .frame(height: 112, alignment: .top)
        }
        .introScript($step, delays: [0.25, 0.45, 0.5, 0.55, 0.3])
    }

    private func card(_ bill: Bill) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(bill.badge)
                    .font(.system(size: LedgerType.body, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).fill(bill.color))
                Spacer()
                Text(verbatim: bill.kind)
                    .balancedMono(size: LedgerType.tiny, weight: .medium)
                    .foregroundStyle(BalancedPalette.meta)
            }
            Spacer()
            Text(bill.name).balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
            Text("12 月账单").balancedFont(size: LedgerType.tiny)
                .foregroundStyle(BalancedPalette.meta)
        }
        .padding(12)
        .frame(width: 124, height: 120)
        .background(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).fill(BalancedPalette.page))
        .overlay(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).stroke(BalancedPalette.rule, lineWidth: 1))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 6)
    }

    private func row(name: LocalizedStringKey, meta: LocalizedStringKey, amount: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(BalancedPalette.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(meta).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            Spacer()
            Text(verbatim: amount)
                .font(.system(size: LedgerType.body, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous).fill(BalancedPalette.sunken))
    }
}

/// Six months of spending grow, the mean draws, two categories fill.
private struct LedgerIntroChartDemo: View {
    @State private var step = 0
    private let months: [LocalizedStringKey] = ["7月", "8月", "9月", "10月", "11月", "12月"]
    private let values: [CGFloat] = [3120, 3460, 2890, 4080, 3350, 2700]
    private let plotHeight: CGFloat = 150

    private var mean: CGFloat { values.dropLast().reduce(0, +) / CGFloat(values.count - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("本月支出").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("¥\(step >= 1 ? 2700 : 0)")
                        .font(.system(size: LedgerType.hero, weight: .semibold).monospacedDigit())
                        .foregroundStyle(BalancedPalette.ink)
                        .contentTransition(.numericText(value: step >= 1 ? 2700 : 0))
                    Text("比均值少 \(Int(((1 - values[5] / mean) * 100).rounded()))%")
                        .balancedFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(BalancedPalette.income)
                        .opacity(step >= 3 ? 1 : 0)
                        .offset(x: step >= 3 ? 0 : -6)
                }
            }

            HStack(alignment: .bottom, spacing: 14) {
                ForEach(values.indices, id: \.self) { index in
                    VStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(index == values.count - 1 ? BalancedPalette.expense : BalancedPalette.edge)
                            .frame(height: step >= 1 ? plotHeight * values[index] / 4200 : 4)
                            .animation(.spring(response: 0.55, dampingFraction: 0.78)
                                .delay(Double(index) * 0.07), value: step >= 1)
                        Text(months[index]).balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: plotHeight + 24, alignment: .bottom)
            .overlay(alignment: .bottom) {
                // The mean of the ended months, dotted across the plot.
                Line()
                    .trim(from: 0, to: step >= 2 ? 1 : 0)
                    .stroke(BalancedPalette.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .frame(height: 1)
                    .offset(y: -(24 + plotHeight * mean / 4200))
            }

            VStack(spacing: 10) {
                category("餐饮", share: 0.38)
                category("交通", share: 0.21)
            }
            .opacity(step >= 3 ? 1 : 0)
        }
        .introScript($step, delays: [0.3, 0.7, 0.45])
    }

    private func category(_ name: LocalizedStringKey, share: CGFloat) -> some View {
        HStack(spacing: 12) {
            Text(name).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                .frame(width: 34, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(BalancedPalette.sunken)
                    .overlay(alignment: .leading) {
                        Capsule().fill(BalancedPalette.ink)
                            .frame(width: step >= 3 ? proxy.size.width * share : 0)
                            .animation(.smooth(duration: 0.6).delay(0.1), value: step)
                    }
            }
            .frame(height: 6)
            Text(verbatim: "\(Int(share * 100))%")
                .font(.system(size: LedgerType.note, weight: .medium).monospacedDigit())
                .foregroundStyle(BalancedPalette.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

/// Amounts start masked, Face ID passes, the figures sharpen, then where the
/// ledger lives.
private struct LedgerIntroPrivacyDemo: View {
    @State private var step = 0

    var body: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("净资产").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    amount("¥128,460.00", size: LedgerType.hero)
                }
                Rectangle().fill(BalancedPalette.rule).frame(height: 1)
                account("招商银行 储蓄卡", "¥32,180.00")
                account("支付宝 余额", "¥4,280.00")
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).fill(BalancedPalette.sunken))
            .overlay {
                Image(systemName: step >= 2 ? "checkmark.circle.fill" : "faceid")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(BalancedPalette.ink)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: step >= 1)
                    .padding(22)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
                    .opacity(step >= 1 && step < 3 ? 1 : 0)
                    .scaleEffect(step >= 1 && step < 3 ? 1 : 0.8)
            }

            VStack(alignment: .leading, spacing: 10) {
                fact("doc.text", "账本是本机上的 Beancount 纯文本")
                fact("arrow.triangle.2.circlepath", "想同步时，接上你自己的 Git 仓库")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .opacity(step >= 4 ? 1 : 0)
            .offset(y: step >= 4 ? 0 : 10)
        }
        .introScript($step, delays: [0.4, 0.7, 0.45, 0.4])
    }

    private var masked: Bool { step < 3 }

    private func amount(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundStyle(BalancedPalette.ink)
            .blur(radius: masked ? size * 0.32 : 0)
            .opacity(masked ? 0.55 : 1)
    }

    private func account(_ name: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(name).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
            Spacer()
            amount(value, size: LedgerType.body)
        }
    }

    private func fact(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 20)
            Text(text).balancedFont(size: LedgerType.body)
        }
        .foregroundStyle(BalancedPalette.secondary)
    }
}

#Preview {
    LedgerIntroView {}
}
