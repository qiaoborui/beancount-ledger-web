import Charts
import SwiftUI

struct BQLQueryView: View {
    var isRoot = false

    var body: some View {
        VStack(spacing: 0) {
            BQLWorkbench()
        }
        .background(BalancedPalette.page)
        .ledgerNavigation(String(localized: "BQL 查询"), isRoot: isRoot, showsTimeRange: true,
                          // Result tables have columns to spare; the query reads wide.
                          readableWidth: LedgerLayout.regularContentWidth)

    }
}

private struct BQLWorkbench: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var query = BQLQueryExamples.defaultQuery
    @State private var runs: [BQLRun] = []
    @State private var activeViews: [UUID: BQLResultViewKind] = [:]
    @State private var history: [BQLHistoryRecord] = []
    @State private var historyLoading = true
    @State private var historyError: String?
    @State private var isRunning = false
    @State private var renameRecord: BQLHistoryRecord?
    @State private var renameTitle = ""
    @State private var deleteRecord: BQLHistoryRecord?
    @State private var mutationRecordID: String?
    @State private var runTask: Task<Void, Never>?


    private var statements: [String] {
        BQLStatements.split(query)
    }

    private var runSummary: String? {
        guard !runs.isEmpty else { return nil }
        let completed = runs.filter { $0.result != nil }.count
        let failed = runs.filter { $0.error != nil }.count
        let rows = runs.reduce(0) { $0 + ($1.result?.rowCount ?? 0) }
        return String(localized: "\(runs.count) 条查询 · \(completed) 完成 · \(failed) 失败 · \(rows) 行")
    }

    private var wide: Bool { horizontalSizeClass == .regular }
    private var canRun: Bool { !statements.isEmpty && query.count <= 12_000 }

    var body: some View {
        LedgerUICardFormPage(identifier: "bql-workbench", margin: wide ? LedgerLayout.regularPagePadding : LedgerSpace.page,
                             top: LedgerLayout.pageTopInset, bottom: 24,
                             widest: wide ? LedgerLayout.regularContentWidth + 2 * LedgerLayout.regularPagePadding : nil, parts: parts, host: { _ in
            AnyView(BalancedEmptyState(glyph: "tablecells", title: String(localized: "等待查询结果"),
                                       detail: String(localized: "运行 BQL 后，这里会显示表格或图表。")))
        })
        // The page's margins are laid once.
        .id(wide)
        .background {
            Button("全部运行") { runAll() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canRun || isRunning)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .task { await loadHistory() }
        .onDisappear {
            runTask?.cancel()
            runTask = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                dismissSensitivePresentations()
            }
        }
        .onChange(of: session.privacyShielded) { _, shielded in
            if shielded {
                dismissSensitivePresentations()
            }
        }
        .alert("重命名查询", isPresented: renamePresented) {
            TextField("查询标题", text: $renameTitle)
            Button("取消", role: .cancel) { renameRecord = nil }
            Button("保存") {
                guard let record = renameRecord else { return }
                Task { await rename(record, title: renameTitle) }
            }
            .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("标题最多 40 个字符。")
        }
        .confirmationDialog(
            "删除这条查询历史？",
            isPresented: deletePresented,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let record = deleteRecord else { return }
                Task { await remove(record) }
            }
            Button("取消", role: .cancel) { deleteRecord = nil }
        } message: {
            Text(deleteRecord?.title ?? "")
        }
    }

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if let runSummary { parts.append(.content(id: "summary", LedgerUIFormWords(text: runSummary, insets: .zero))) }
        parts.append(.content(id: "desk", LedgerUIQueryDesk(editor: editor, history: pastQueries, wide: wide), gap: LedgerSpace.card))
        if runs.isEmpty { parts.append(.hosted(id: "empty", gap: LedgerSpace.card)) }
        for (index, run) in runs.enumerated() { parts.append(.content(id: run.id.uuidString, panel(run, index), gap: LedgerSpace.card)) }
        return parts
    }

    private var editor: LedgerUIQueryEditor {
        LedgerUIQueryEditor(
            text: query, count: String(localized: "\(statements.count) 条语句 · 最多 12,000 字符"), long: query.count > 12_000,
            running: isRunning, enabled: canRun, change: LedgerUIFormAction { query = $0 }, run: LedgerUIFormAction { runAll() })
    }

    private var pastQueries: LedgerUIQueryHistory {
        let examples = BQLQueryExamples.all
        let lines: [LedgerUIQueryHistory.Line] = history.isEmpty
            ? examples.map { .init(id: $0.id, title: $0.title, query: BQLHistoryDateText.oneLine($0.query)) }
            : history.map { record in
                .init(id: record.id, title: record.title, query: BQLHistoryDateText.oneLine(record.query),
                      note: String(localized: "\(BQLHistoryDateText.format(record.lastRunAt)) · \(record.runCount) 次"), busy: mutationRecordID == record.id)
            }
        return LedgerUIQueryHistory(
            title: history.isEmpty ? String(localized: "示例查询") : String(localized: "查询历史"), count: history.isEmpty ? nil : "\(history.count)",
            loading: historyLoading, failure: historyError, lines: lines, enabled: !isRunning,
            choose: LedgerUIFormAction { index in query = history.isEmpty ? examples[index].query : history[index].query },
            act: LedgerUIFormAction { index, deed in act(deed, on: history[index]) })
    }

    private func act(_ deed: LedgerUIQueryHistory.Deed, on record: BQLHistoryRecord) {
        switch deed {
        case .run:
            query = record.query
            startRun(BQLStatements.split(record.query), historyQuery: record.query)
        case .rename:
            renameTitle = record.title
            renameRecord = record
        case .delete: deleteRecord = record
        }
    }

    private func panel(_ run: BQLRun, _ index: Int) -> LedgerUIQueryResult {
        let model = run.result.flatMap(BQLChartModel.init)
        let kinds = BQLResultViewKind.allCases
        let wanted = activeViews[run.id] ?? .table
        let kind = wanted.fits(model) ? wanted : .table
        let place = kinds.firstIndex(of: kind) ?? 0
        let visible = session.amountsVisible
        let found: LedgerUIQueryResult.Found = if let error = run.error {
            .failed(error)
        } else if let result = run.result {
            result.rows.isEmpty ? .nothing : kind == .table ? .table : .chart(place)
        } else {
            .waiting
        }
        return LedgerUIQueryResult(
            id: run.id, number: index + 1, query: BQLHistoryDateText.oneLine(run.query),
            count: run.result.map { String(localized: "\($0.rowCount) 行 · \($0.valuationCurrency)") },
            modes: kinds.map { .init(title: $0.title, symbol: $0.systemImage, enabled: $0.fits(model)) }, mode: place,
            found: found, result: run.result, visible: visible, wide: wide,
            chart: model.map { model in { AnyView(BQLResultChart(model: model, kind: kind, amountsVisible: visible)) } },
            choose: LedgerUIFormAction { activeViews[run.id] = kinds[$0] })
    }

    private func runAll() {
        startRun(statements, historyQuery: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var renamePresented: Binding<Bool> {
        Binding(
            get: { renameRecord != nil },
            set: { if !$0 { renameRecord = nil } }
        )
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { deleteRecord != nil },
            set: { if !$0 { deleteRecord = nil } }
        )
    }

    private func startRun(_ requestedStatements: [String], historyQuery: String) {
        guard !isRunning else { return }
        runTask?.cancel()
        runTask = Task {
            await execute(requestedStatements, historyQuery: historyQuery)
        }
    }

    @MainActor
    private func execute(_ requestedStatements: [String], historyQuery: String) async {
        let selected = requestedStatements
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !selected.isEmpty, !isRunning else { return }

        isRunning = true
        runs = selected.map { BQLRun(query: $0) }
        activeViews = [:]
        defer { isRunning = false }

        var allSucceeded = true
        for index in runs.indices {
            guard !Task.isCancelled else { return }
            do {
                let result = try await session.runBQL(query: runs[index].query)
                guard !Task.isCancelled else { return }
                runs[index].result = result
            } catch is CancellationError {
                return
            } catch {
                allSucceeded = false
                runs[index].error = error.localizedDescription
            }
        }

        if allSucceeded, !historyQuery.isEmpty {
            await remember(historyQuery)
        }
    }

    @MainActor
    private func loadHistory() async {
        let snapshot = history
        historyLoading = true
        defer { historyLoading = false }
        do {
            let loaded = try await session.loadBQLHistory()
            history = sortHistory(
                BQLHistoryMerge.reconcile(loaded: loaded, snapshot: snapshot, current: history)
            )
            historyError = nil
        } catch is CancellationError {
            return
        } catch {
            historyError = String(localized: "查询历史暂时无法加载")
        }
    }

    @MainActor
    private func remember(_ query: String) async {
        do {
            let record = try await session.saveBQLHistory(query: query)
            history = sortHistory([record] + history.filter { $0.id != record.id })
            historyError = nil

            do {
                let titled = try await session.generateBQLHistoryTitle(id: record.id)
                history = history.map { $0.id == titled.id ? titled : $0 }
            } catch is CancellationError {
                return
            } catch {
                // The server fallback title remains usable.
            }
        } catch is CancellationError {
            return
        } catch {
            historyError = String(localized: "查询已完成，历史未同步")
        }
    }

    @MainActor
    private func rename(_ record: BQLHistoryRecord, title: String) async {
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !trimmed.isEmpty else { return }
        renameRecord = nil
        mutationRecordID = record.id
        defer { mutationRecordID = nil }
        do {
            let updated = try await session.renameBQLHistory(id: record.id, title: trimmed)
            history = history.map { $0.id == updated.id ? updated : $0 }
            historyError = nil
        } catch is CancellationError {
            return
        } catch {
            historyError = String(localized: "标题保存失败")
        }
    }

    @MainActor
    private func remove(_ record: BQLHistoryRecord) async {
        deleteRecord = nil
        mutationRecordID = record.id
        defer { mutationRecordID = nil }
        do {
            try await session.deleteBQLHistory(id: record.id)
            history.removeAll { $0.id == record.id }
            historyError = nil
        } catch is CancellationError {
            return
        } catch {
            historyError = String(localized: "历史记录删除失败")
        }
    }

    private func sortHistory(_ records: [BQLHistoryRecord]) -> [BQLHistoryRecord] {
        records.sorted { $0.lastRunAt > $1.lastRunAt }
    }

    private func dismissSensitivePresentations() {
        renameRecord = nil
        renameTitle = ""
        deleteRecord = nil
    }
}

private struct BQLRun: Identifiable {
    let id = UUID()
    let query: String
    var result: BQLResult?
    var error: String?
}

private enum BQLResultViewKind: String, CaseIterable {
    case table
    case bar
    case pie
    case line

    var title: String {
        switch self {
        case .table: String(localized: "表格")
        case .bar: String(localized: "柱状图")
        case .pie: String(localized: "饼图")
        case .line: String(localized: "折线图")
        }
    }

    var systemImage: String {
        switch self {
        case .table: "tablecells"
        case .bar: "chart.bar"
        case .pie: "chart.pie"
        case .line: "chart.xyaxis.line"
        }
    }

    /// Whether what was found can be shown this way.
    func fits(_ model: BQLChartModel?) -> Bool {
        switch self {
        case .table: true
        case .bar: model?.data.isEmpty == false
        case .pie: model?.data.contains { $0.value > 0 } == true
        case .line: model?.canLine == true
        }
    }
}

private struct BQLChartDatum: Identifiable {
    let id: Int
    let label: String
    let value: Double
}

private struct BQLChartModel {
    let labelColumn: BQLColumn
    let valueColumn: BQLColumn
    let data: [BQLChartDatum]
    let canLine: Bool

    init?(_ result: BQLResult) {
        guard let valueIndex = result.columns.firstIndex(where: \.isNumeric) else {
            return nil
        }
        let labelCandidates = result.columns.indices.filter {
            $0 != valueIndex && !result.columns[$0].isNumeric
        }
        guard let labelIndex = labelCandidates.max(by: { left, right in
            let leftCount = Set(result.rows.compactMap { row in
                row.indices.contains(left) ? row[left].plainText : nil
            }.filter { !$0.isEmpty }).count
            let rightCount = Set(result.rows.compactMap { row in
                row.indices.contains(right) ? row[right].plainText : nil
            }.filter { !$0.isEmpty }).count
            if leftCount == rightCount {
                return !result.columns[left].isTimeDimension && result.columns[right].isTimeDimension
            }
            return leftCount < rightCount
        }) else {
            return nil
        }
        let values = result.rows.enumerated().compactMap { index, row -> BQLChartDatum? in
            guard row.indices.contains(valueIndex),
                  let value = row[valueIndex].numberValue,
                  value.isFinite else {
                return nil
            }
            let label: String
            if row.indices.contains(labelIndex), !row[labelIndex].plainText.isEmpty {
                label = row[labelIndex].plainText
            } else {
                label = String(localized: "行 \(index + 1)")
            }
            return BQLChartDatum(id: index, label: label, value: value)
        }
        guard !values.isEmpty else { return nil }
        labelColumn = result.columns[labelIndex]
        valueColumn = result.columns[valueIndex]
        data = values
        canLine = labelColumn.isTimeDimension && Set(values.map(\.label)).count > 1
    }
}

private struct BQLResultChart: View {
    let model: BQLChartModel
    let kind: BQLResultViewKind
    let amountsVisible: Bool

    @State private var selectedID: Int?

    private var visibleData: [BQLChartDatum] {
        if kind == .pie {
            return Array(model.data.filter { $0.value > 0 }.prefix(12))
        }
        return Array(model.data.prefix(80))
    }

    private var axis: LedgerChartAxis {
        LedgerChartAxis(labels: visibleData.map(\.label), referenceLabel: visibleData.first?.label)
    }

    private var selectedDatum: BQLChartDatum? {
        selectedID.flatMap { id in visibleData.first { $0.id == id } }
    }

    var body: some View {
        if model.valueColumn.type == "money" && !amountsVisible {
            VStack(spacing: LedgerSpace.small) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(BalancedPalette.ink)
                Text("显示金额后可查看图表")
                    .balancedFont(size: LedgerType.note, weight: .medium)
                    .foregroundStyle(BalancedPalette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 230)
            .accessibilityLabel("金额已隐藏")
        } else {
            ZStack(alignment: .topTrailing) {
                chart
                    .accessibilityLabel("BQL \(kind.title)图，可点按或拖动查看数据")
                if let selectedDatum {
                    chartSelectionLabel(selectedDatum)
                }
            }
                .frame(height: 250)
                .padding(LedgerSpace.card)
        }
    }

    @ViewBuilder
    private var chart: some View {
        switch kind {
        case .bar:
            Chart(Array(visibleData.enumerated()), id: \.element.id) { index, item in
                BarMark(
                    x: .value(model.labelColumn.name, axis.position(at: index)),
                    y: .value(model.valueColumn.name, displayValue(item.value))
                )
                .foregroundStyle(BalancedPalette.chartAccent)
                .cornerRadius(3)
                .opacity(selectedID == nil || selectedID == item.id ? 1 : 0.34)

                if selectedID == item.id {
                    RuleMark(x: .value("选中项目", axis.position(at: index)))
                        .foregroundStyle(BalancedPalette.ruleStrong)
                }
            }
            .chartXScale(domain: axis.domain)
            .chartXAxis { chartXAxisMarks }
            .chartYAxis { chartAxisMarks }
            .chartOverlay { proxy in selectionOverlay(proxy: proxy) }
            .accessibilityIdentifier("bql-bar-chart")
        case .line:
            Chart(Array(visibleData.enumerated()), id: \.element.id) { index, item in
                LineMark(
                    x: .value(model.labelColumn.name, axis.position(at: index)),
                    y: .value(model.valueColumn.name, displayValue(item.value))
                )
                .foregroundStyle(BalancedPalette.chartAccent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                PointMark(
                    x: .value(model.labelColumn.name, axis.position(at: index)),
                    y: .value(model.valueColumn.name, displayValue(item.value))
                )
                .foregroundStyle(BalancedPalette.chartAccent)
                .symbolSize(selectedID == item.id ? 48 : 18)

                if selectedID == item.id {
                    RuleMark(x: .value("选中项目", axis.position(at: index)))
                        .foregroundStyle(BalancedPalette.ruleStrong)
                }
            }
            .chartXScale(domain: axis.domain)
            .chartXAxis { chartXAxisMarks }
            .chartYAxis { chartAxisMarks }
            .chartOverlay { proxy in selectionOverlay(proxy: proxy) }
            .accessibilityIdentifier("bql-line-chart")
        case .pie:
            Chart(visibleData) { item in
                SectorMark(
                    angle: .value(model.valueColumn.name, displayValue(item.value)),
                    innerRadius: .ratio(0.5),
                    outerRadius: .ratio(selectedID == item.id ? 1 : 0.92),
                    angularInset: 1
                )
                .cornerRadius(2)
                .foregroundStyle(BQLChartColors.color(item.id))
                .opacity(selectedID == nil || selectedID == item.id ? 1 : 0.42)
            }
            .chartLegend(.hidden)
            .chartOverlay { proxy in pieSelectionOverlay(proxy: proxy) }
            .accessibilityIdentifier("bql-pie-chart")
        case .table:
            EmptyView()
        }
    }

    private func displayValue(_ value: Double) -> Double {
        model.valueColumn.type == "money" ? value / 100 : value
    }

    private func datum(atAngle angle: Double?) -> BQLChartDatum? {
        guard let angle else { return nil }
        var upperBound = 0.0
        for item in visibleData {
            upperBound += max(displayValue(item.value), 0)
            if angle <= upperBound { return item }
        }
        return visibleData.last
    }

    private func selectionOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard let plotFrame = proxy.plotFrame else { return }
                            let frame = geometry[plotFrame]
                            let x = value.location.x - frame.minX
                            guard x >= 0, x <= frame.width,
                                  let position: Double = proxy.value(atX: x),
                                  let index = axis.nearestIndex(to: position),
                                  visibleData.indices.contains(index) else { return }
                            selectedID = visibleData[index].id
                        }
                )
        }
    }

    private func pieSelectionOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard let plotFrame = proxy.plotFrame else { return }
                            let frame = geometry[plotFrame]
                            guard frame.contains(value.location) else { return }

                            let offsetX = value.location.x - frame.midX
                            let offsetY = value.location.y - frame.midY
                            var radians = atan2(offsetX, -offsetY)
                            if radians < 0 { radians += 2 * .pi }

                            let total = visibleData.reduce(0) {
                                $0 + max(displayValue($1.value), 0)
                            }
                            guard total > 0 else { return }
                            selectedID = datum(atAngle: radians / (2 * .pi) * total)?.id
                        }
                )
        }
    }

    private func chartSelectionLabel(_ item: BQLChartDatum) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.label)
                .balancedFont(size: LedgerType.note, weight: .semibold)
                .foregroundStyle(BalancedPalette.secondary)
                .lineLimit(1)
            Text(selectionValue(item.value))
                .balancedFont(size: LedgerType.note, weight: .semibold).monospacedDigit()
                .foregroundStyle(BalancedPalette.ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(BalancedPalette.sunken.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                .stroke(BalancedPalette.rule, lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("bql-chart-selection")
    }

    private func selectionValue(_ value: Double) -> String {
        if model.valueColumn.type == "money" {
            return "\(model.valueColumn.name)  \(BQLNumberText.money(value))"
        }
        return "\(model.valueColumn.name)  \(BQLNumberText.number(value))"
    }

    @AxisContentBuilder
    private var chartXAxisMarks: some AxisContent {
        AxisMarks(position: .bottom, values: axis.tickPositions(maxCount: 5)) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                .foregroundStyle(BalancedPalette.rule)
            AxisTick().foregroundStyle(BalancedPalette.ruleStrong)
            AxisValueLabel(collisionResolution: .disabled) {
                if let position = value.as(Double.self),
                   let index = axis.nearestIndex(to: position),
                   visibleData.indices.contains(index) {
                    Text(compactAxisLabel(visibleData[index].label))
                        .balancedFont(size: LedgerType.tiny, weight: .medium).monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 58)
                }
            }
        }
    }

    private func compactAxisLabel(_ label: String) -> String {
        if axis.usesTimeScale {
            let position = axis.points.first(where: { $0.label == label })?.position ?? 0
            return axis.shortLabel(nearestTo: position)
        }
        return label.split(separator: ":").last.map(String.init) ?? label
    }

    @AxisContentBuilder
    private var chartAxisMarks: some AxisContent {
        AxisMarks(position: .leading) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                .foregroundStyle(BalancedPalette.rule)
            AxisValueLabel {
                if let number = value.as(Double.self) {
                    Text(BQLNumberText.compact(number))
                        .balancedFont(size: LedgerType.tiny, weight: .medium).monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary)
                }
            }
        }
    }
}

/// The app's series colours.
private enum BQLChartColors {
    static func color(_ index: Int) -> Color {
        BalancedPalette.chartSeries(index)
    }
}

enum BQLNumberText {
    static func money(_ minorUnits: Double) -> String {
        decimal(minorUnits / 100, minimumFractionDigits: 2, maximumFractionDigits: 2)
    }

    static func number(_ value: Double) -> String {
        decimal(value, minimumFractionDigits: 0, maximumFractionDigits: 6)
    }

    static func compact(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = LedgerLocale.current
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        let absolute = abs(value)
        let scaled: (Double, String)
        switch absolute {
        case 100_000_000... where LedgerLocale.usesChineseNumberUnits: scaled = (value / 100_000_000, String(localized: "亿"))
        case 10_000... where LedgerLocale.usesChineseNumberUnits: scaled = (value / 10_000, "w")
        case 1_000_000_000...: scaled = (value / 1_000_000_000, "B")
        case 1_000_000...: scaled = (value / 1_000_000, "M")
        case 1_000...: scaled = (value / 1_000, "k")
        default: scaled = (value, "")
        }
        return "\(formatter.string(from: NSNumber(value: scaled.0)) ?? String(scaled.0))\(scaled.1)"
    }

    private static func decimal(
        _ value: Double,
        minimumFractionDigits: Int,
        maximumFractionDigits: Int
    ) -> String {
        let formatter = NumberFormatter()
        formatter.locale = LedgerLocale.current
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = minimumFractionDigits
        formatter.maximumFractionDigits = maximumFractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

private enum BQLHistoryDateText {
    static func oneLine(_ query: String) -> String { query.replacingOccurrences(of: "\n", with: " ") }

    static func format(_ raw: String) -> String {
        let input = ISO8601DateFormatter()
        input.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = input.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return String(localized: "刚刚运行") }
        return date.formatted(.dateTime.month(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(LedgerLocale.current))
    }
}

private struct BQLQueryExample: Identifiable {
    let id: String
    let title: String
    let query: String
}

private enum BQLQueryExamples {
    private static var year: Int {
        Calendar.current.component(.year, from: Date())
    }

    static var defaultQuery: String {
        """
        SELECT month, account, sum(value) AS total
        FROM postings
        WHERE date >= '\(year)-01-01' AND account LIKE 'Expenses:%'
        GROUP BY month, account
        ORDER BY month DESC, total DESC
        LIMIT 100
        """
    }

    static var all: [BQLQueryExample] {
        [
            BQLQueryExample(id: "monthly", title: String(localized: "月度分类支出"), query: defaultQuery),
            BQLQueryExample(
                id: "merchants",
                title: String(localized: "商户排行"),
                query: """
                SELECT payee, count(*) AS tx_count, sum(value) AS total
                FROM transactions
                WHERE date >= '\(year)-01-01' AND type = 'expense'
                GROUP BY payee
                ORDER BY total DESC
                LIMIT 50
                """
            ),
            BQLQueryExample(
                id: "income",
                title: String(localized: "收入账户"),
                query: """
                SELECT month, account, sum(value) AS total
                FROM postings
                WHERE account LIKE 'Income:%'
                GROUP BY month, account
                ORDER BY month DESC
                LIMIT 100
                """
            ),
            BQLQueryExample(
                id: "compound",
                title: String(localized: "复合条件与聚合筛选"),
                query: """
                SELECT payee, count(*) AS tx_count, sum(value) AS total
                FROM transactions
                WHERE (payee ~ 'coffee|store' OR 'food' IN tags) AND date BETWEEN '\(year)-01-01' AND '\(year)-12-31'
                GROUP BY payee
                HAVING tx_count >= 2 OR total > 1000
                ORDER BY total DESC
                LIMIT 50
                """
            ),
        ]
    }
}
