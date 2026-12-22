import XCTest
@testable import LedgerMobile

@MainActor
final class TransactionListModelTests: XCTestCase {
    private func row(_ line: Int, _ date: String, payee: String = "Synthetic", amount: Int = 125) -> LedgerTransaction {
        LedgerTransaction(date: date, payee: payee, narration: "note \(line)",
            postings: [LedgerPosting(account: "Expenses:Food", amount: amount, currency: "CNY"),
                       LedgerPosting(account: "Assets:Cash", amount: -amount, currency: "CNY")],
            source: TransactionSource(file: "synthetic.bean", line: line, hash: "row-\(line)"))
    }

    /// Newest first, `perDay` rows a day, so windows split days.
    private func ledger(_ count: Int, perDay: Int = 7) -> [LedgerTransaction] {
        (0..<count).map { index in
            let day = index / perDay
            return row(index + 1, String(format: "2026-%02d-%02d", 12 - day / 28, 28 - day % 28), amount: 100 + index * 37 % 991)
        }
    }

    private func grouped(_ rows: [LedgerTransaction]) -> [(date: String, lines: [Int])] {
        Dictionary(grouping: rows, by: \.date).map { ($0.key, $0.value.map(\.source.line)) }.sorted { $0.0 > $1.0 }
    }

    private func assertDays(_ sections: TransactionDaySections, _ rows: [LedgerTransaction],
                            file: StaticString = #filePath, line: UInt = #line) {
        let expected = grouped(rows)
        XCTAssertEqual(sections.days.map(\.date), expected.map(\.date), file: file, line: line)
        XCTAssertEqual(sections.days.map { $0.transactions.map(\.source.line) }, expected.map(\.lines), file: file, line: line)
    }

    func testAppendedWindowsGroupLikeOneList() {
        let rows = ledger(292)
        var sections = TransactionDaySections()
        for start in stride(from: 0, to: rows.count, by: 100) {
            sections.append(Array(rows[start..<min(rows.count, start + 100)]))
        }
        assertDays(sections, rows)
        XCTAssertEqual(sections, TransactionDaySections(rows))
    }

    func testRowsOutOfDateOrderStillLandInTheirDay() {
        let rows = [row(1, "2026-09-20"), row(2, "2026-09-23"), row(3, "2026-09-20"), row(4, "2026-09-21"),
                    row(5, "2026-09-23"), row(6, "2026-09-01"), row(7, "2026-12-31")]
        assertDays(TransactionDaySections(rows), rows)
    }

    func testDayLabelMatchesTheCalendar() throws {
        let weekdays = LedgerDateLabel.shortWeekdaySymbols
        let calendar = LedgerDateRange.calendar
        var day = try XCTUnwrap(LedgerDateRange.parse("2019-12-25"))
        for _ in 0..<900 {
            let raw = LedgerDateRange.format(day)
            let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
            let label = TransactionDaySections.label(raw, weekdays: weekdays)
            XCTAssertEqual(label.monthDay, String(format: "%02d/%02d", parts.month!, parts.day!), raw)
            XCTAssertEqual(label.weekday, weekdays[parts.weekday! - 1], raw)
            day = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        }
        for raw in ["", "not a date", "2026-13-01"] {
            let label = TransactionDaySections.label(raw, weekdays: weekdays)
            XCTAssertEqual(label.monthDay, raw)
            XCTAssertEqual(label.weekday, "")
        }
    }

    func testCacheExtendsOnAppendAndRebuildsOnAnythingElse() {
        let cache = TransactionListCache()
        let rows = ledger(300)
        var filter = LedgerTransactionFilter()
        _ = cache.content(source: Array(rows.prefix(100)), generation: 1, filter: filter)
        var content = cache.content(source: Array(rows.prefix(200)), generation: 1, filter: filter)
        XCTAssertEqual(content.rows, Array(rows.prefix(200)))
        assertDays(content.sections, content.rows)

        // A replaced list of the same length is another list.
        let replaced = rows.suffix(200).map { row($0.source.line + 1_000, $0.date) }
        content = cache.content(source: replaced, generation: 2, filter: filter)
        XCTAssertEqual(content.rows, replaced)
        assertDays(content.sections, replaced)

        filter.query = "note 1"
        content = cache.content(source: replaced, generation: 2, filter: filter)
        XCTAssertEqual(content.rows, replaced.filter(filter.matches))
        XCTAssertFalse(content.rows.isEmpty)

        content = cache.content(source: replaced, generation: 2, filter: .init(), hidden: [replaced[0].id])
        XCTAssertEqual(content.rows, Array(replaced.dropFirst()))

        // Rows without a generation are compared.
        content = cache.content(source: Array(rows.prefix(3)), generation: nil, filter: .init())
        XCTAssertEqual(content.rows.count, 3)
        content = cache.content(source: Array(rows[3..<6]), generation: nil, filter: .init())
        XCTAssertEqual(content.rows, Array(rows[3..<6]))
        XCTAssertTrue(cache.content(source: [], generation: 3, filter: .init()).rows.isEmpty)
    }

    func testTableRowsExtendInEveryOrder() {
        let labels = ["Expenses:Food": "餐饮"]
        let orders = [TransactionListCache.defaultTableOrder,
                      [KeyPathComparator(\TransactionTableRow.date)],
                      [KeyPathComparator(\TransactionTableRow.signedMinorUnits, order: .reverse)]]
        // The last window goes back in time order, which sequence numbers must follow.
        let rows = ledger(200) + [row(500, "2026-12-28"), row(501, "2026-01-01")]
        for order in orders {
            let cache = TransactionListCache()
            for count in [100, 200, 202] {
                let loaded = Array(rows.prefix(count))
                _ = cache.content(source: loaded, generation: 1, filter: .init())
                let expected = TransactionTableSorting.sorted(
                    TransactionTableSorting.rows(loaded, accountLabels: labels), using: order)
                XCTAssertEqual(cache.tableRows(accountLabels: labels, order: order), expected)
            }
            XCTAssertEqual(cache.tableRows(accountLabels: [:], order: order).first?.category, "Food")
        }
    }

    func testRunwayCountsRowsBelowTheFurthestSeen() {
        let cache = TransactionListCache()
        let rows = ledger(600)
        _ = cache.content(source: rows, generation: 1, filter: .init())
        XCTAssertFalse(cache.rowAppeared(rows[10].id))
        XCTAssertTrue(cache.rowAppeared(rows[250].id))
        XCTAssertEqual(cache.runway, 349)
        XCTAssertTrue(cache.rowAppeared(rows[0].id), "scrolling back up does not shorten the way already covered")
        _ = cache.content(source: rows, generation: 2, filter: .init())
        XCTAssertEqual(cache.runway, 600)
    }

    func testReadRowsWaitForARestUnlessTheEndIsNear() async throws {
        let cache = TransactionListCache()
        let rows = ledger(200)
        _ = cache.content(source: rows, generation: 1, filter: .init())
        func hold() -> (task: Task<Void, Never>, done: () -> Bool) {
            var finished = false
            let task = Task { await cache.waitUntilRowsCanBeAdded(); finished = true }
            return (task, { finished })
        }
        // Scrolling: held. At rest: added after the pause.
        cache.scrollChanged(atRest: false)
        var held = hold()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(held.done())
        cache.scrollChanged(atRest: true)
        await held.task.value

        // Still scrolling, but close to the end.
        cache.scrollChanged(atRest: false)
        held = hold()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(held.done())
        _ = cache.rowAppeared(rows[150].id)
        await held.task.value

        // Asked for outright, and cancelled.
        _ = cache.content(source: rows, generation: 2, filter: .init())
        held = hold()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(held.done())
        cache.releaseRows()
        await held.task.value
        held = hold()
        held.task.cancel()
        await held.task.value
    }
}
