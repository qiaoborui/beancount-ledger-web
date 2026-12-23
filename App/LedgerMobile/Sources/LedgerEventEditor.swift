import SwiftUI

/// Names a tag and gives it its dates, or makes it a 长期标签. The page shows
/// the directive it writes.
struct LedgerEventEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    /// nil starts a new event.
    let event: LedgerEvent?
    var onSave: (String) -> Void = { _ in }

    @State private var name = ""
    @State private var tag = ""
    @State private var kind = LedgerEventKind.event
    @State private var start = Date()
    @State private var end = Date()
    @State private var ended = true
    @State private var prepared = false
    @State private var busy = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private var record: LedgerEventRecord {
        let first = LedgerDateRange.format(start)
        return LedgerEventRecord(tag: event?.tag ?? LedgerTagRules.normalized([tag]).first ?? "",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
            start: kind == .event ? first : nil, end: kind == .event && ended ? LedgerDateRange.format(end) : nil,
            date: kind == .event ? first : event?.record?.date ?? event?.firstDate ?? LedgerDateRange.today(now: session.now),
            unknownLines: event?.record?.unknownLines ?? [])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LedgerSpace.card) {
                    if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                    nameCard
                    dateCard
                    preview
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.top, 6)
                .padding(.bottom, LedgerSpace.section)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                // The keyboard's 完成 floats over this place.
                if !focused {
                    Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "保存"), loading: busy) }
                        .buttonStyle(.plain)
                        .disabled(busy || record.tag.isEmpty)
                        .opacity(record.tag.isEmpty ? 0.4 : 1)
                        .padding(.horizontal, LedgerSpace.page)
                        .padding(.vertical, LedgerSpace.small)
                        .background(BalancedPalette.page)
                        .accessibilityIdentifier("event-save")
                }
            }
            .navigationTitle(event == nil ? "新建事件" : "编辑事件")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("event-cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = false }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
        .onChange(of: start) { old, new in
            // Moving the first day past the last moves the event, not its length.
            guard prepared, new > end else { return }
            end = Calendar.current.date(byAdding: .day, value: Calendar.current.dateComponents([.day], from: old, to: end).day ?? 0, to: new) ?? new
        }
    }

    private var nameCard: some View {
        LedgerCard {
            LedgerRecurringField(title: String(localized: "名称")) {
                TextField("例如：东京", text: $name)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .accessibilityIdentifier("event-name")
            }
            LedgerRecurringField(title: String(localized: "标签")) {
                if let event {
                    Text(verbatim: "#" + event.tag).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
                } else {
                    TextField("例如：tokyo-trip", text: $tag)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .focused($focused)
                        .accessibilityIdentifier("event-tag")
                }
            }
        }
    }

    private var dateCard: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            LedgerCard {
                LedgerCardSegments(options: LedgerEventKind.allCases, selection: $kind, title: \.title,
                                   identifier: { "event-kind-\($0.rawValue)" })
                    .padding(LedgerSpace.medium)
                if kind == .event {
                    LedgerRecurringField(title: String(localized: "开始")) {
                        DatePicker("开始", selection: $start, displayedComponents: .date).labelsHidden().recurringControlSize()
                            .accessibilityIdentifier("event-start")
                    }
                    LedgerRecurringField(title: String(localized: "已定结束日期")) {
                        Toggle("已定结束日期", isOn: $ended).labelsHidden().accessibilityIdentifier("event-has-end")
                    }
                    if ended {
                        LedgerRecurringField(title: String(localized: "结束")) {
                            DatePicker("结束", selection: $end, in: start..., displayedComponents: .date).labelsHidden().recurringControlSize()
                                .accessibilityIdentifier("event-end")
                        }
                    }
                }
            }
            Text(hint).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LedgerSpace.card)
        }
    }

    private var hint: String {
        if kind == .tag { return String(localized: "长期标签不按起止日期算，适合待报销、健身这类一直在用的标签。") }
        let trip = LedgerEventGuess.isTrip(tag: record.tag, name: record.name)
        let before = trip ? String(localized: "开始日之前的交易算「出发前」，不计入日均。") : String(localized: "开始日之前的交易算「开始前」，不计入日均。")
        return event?.isGuessed == true ? String(localized: "日期按最密集的几天猜出，可以改。") + before : before
    }

    @ViewBuilder private var preview: some View {
        if !record.tag.isEmpty {
            LedgerCard(padding: LedgerSpace.card) {
                VStack(alignment: .leading, spacing: LedgerSpace.small) {
                    Text("写入 events.bean").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    Text(verbatim: LedgerEventsFile.directive(record).joined(separator: "\n"))
                        .balancedMono(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func prepare() {
        guard !prepared else { return }
        name = event.flatMap { $0.name == $0.tag ? "" : $0.name } ?? ""
        kind = event?.kind ?? .event
        // A 长期标签 made into an event starts from what a guess would give.
        let guess = event.flatMap { LedgerEventGuess.range($0.days) }
        start = (event?.start ?? guess?.start).flatMap(LedgerDateRange.parse) ?? session.now
        end = (event?.end ?? (event?.start == nil ? guess?.end : nil)).flatMap(LedgerDateRange.parse) ?? max(start, session.now)
        ended = event?.record?.kind != .event || event?.end != nil
        Task { @MainActor in prepared = true }
    }

    private func save() async {
        guard !busy else { return }
        focused = false
        busy = true
        defer { busy = false }
        do {
            let record = record
            try record.validate()
            try await session.saveEvent(record, isNew: event == nil)
            LedgerFeedback.selection()
            dismiss()
            onSave(record.tag)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
