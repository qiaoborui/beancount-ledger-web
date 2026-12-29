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
            LedgerUICardFormPage(margin: LedgerSpace.page, top: 6, bottom: LedgerSpace.section, parts: parts, dock: LedgerUICardDock(
                id: "event-save", title: String(localized: "保存"), enabled: !record.tag.isEmpty, busy: busy, covered: true,
                tap: LedgerUIFormAction { Task { await save() } }))
            .ledgerToast($errorMessage)
            .navigationTitle(event == nil ? "新建事件" : "编辑事件")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("event-cancel")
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

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .card(id: "names", [nameField, tagField]),
            .card(id: "dates", dateItems, gap: LedgerSpace.card),
            .note(id: "event-hint", hint),
        ]
        if !record.tag.isEmpty {
            parts.append(.content(id: "directive", LedgerUIEventDirective(text: LedgerEventsFile.directive(record).joined(separator: "\n")),
                                  gap: LedgerSpace.card))
        }
        return parts
    }

    private var nameField: LedgerUICardItem {
        .field(LedgerUICardField(id: "event-name", title: String(localized: "名称"),
                                 control: .text(name, placeholder: String(localized: "例如：东京"), kind: .words),
                                 write: LedgerUIFormAction { name = $0 }))
    }

    private var tagField: LedgerUICardItem {
        if let event {
            return .field(LedgerUICardField(id: "event-tag", title: String(localized: "标签"), control: .value("#" + event.tag), token: .secondary))
        }
        return .field(LedgerUICardField(id: "event-tag", title: String(localized: "标签"),
                                        control: .text(tag, placeholder: String(localized: "例如：tokyo-trip"), kind: .ascii),
                                        write: LedgerUIFormAction { tag = $0 }))
    }

    private var dateItems: [LedgerUICardItem] {
        let kinds = LedgerEventKind.allCases
        var items: [LedgerUICardItem] = [.choice(LedgerUICardChoice(
            id: "event-kind", titles: kinds.map(\.title), identifiers: kinds.map { "event-kind-\($0.rawValue)" },
            chosen: kinds.firstIndex(of: kind) ?? 0, choose: LedgerUIFormAction { kind = kinds[$0] }))]
        guard kind == .event else { return items }
        items.append(.field(LedgerUICardField(id: "event-start", title: String(localized: "开始"), control: .date(start),
                                              pick: LedgerUIFormAction { start = $0 })))
        items.append(.field(LedgerUICardField(id: "event-has-end", title: String(localized: "已定结束日期"), control: .toggle(ended),
                                              set: LedgerUIFormAction { ended = $0 })))
        if ended {
            items.append(.field(LedgerUICardField(id: "event-end", title: String(localized: "结束"), control: .date(end), earliest: start,
                                                  pick: LedgerUIFormAction { end = $0 })))
        }
        return items
    }

    private var hint: String {
        if kind == .tag { return String(localized: "长期标签不按起止日期算，适合待报销、健身这类一直在用的标签。") }
        let trip = LedgerEventGuess.isTrip(tag: record.tag, name: record.name)
        let before = trip ? String(localized: "开始日之前的交易算「出发前」，不计入日均。") : String(localized: "开始日之前的交易算「开始前」，不计入日均。")
        return event?.isGuessed == true ? String(localized: "日期按最密集的几天猜出，可以改。") + before : before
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
        LedgerUI.endEditing()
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
