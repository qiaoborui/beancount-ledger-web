import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerRecurringTests: XCTestCase {
    private func rule(id: String = "3f2a9c1e", start: String = "2026-01-31", unit: LedgerRecurringUnit = .month,
                      interval: Int = 1, next: String? = nil, until: String? = nil) -> LedgerRecurringRule {
        LedgerRecurringRule(id: id, name: "房租", start: start, unit: unit, interval: interval, next: next ?? start,
                            until: until, amount: "3500.00", currency: "CNY",
                            fromAccount: "Assets:Bank", toAccount: "Expenses:Rent")
    }

    // MARK: Schedule

    func testMonthEndKeepsItsDayAfterAShortMonth() {
        XCTAssertEqual(LedgerRecurringSchedule.due(rule(), today: "2026-05-31"),
                       ["2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30", "2026-05-31"])
    }

    func testEveryUnitAndIntervalStepsFromTheAnchor() {
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2026-01-31", of: rule(unit: .day, interval: 10)), "2026-02-10")
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2026-02-01", of: rule(unit: .week, interval: 2)), "2026-02-14")
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2026-01-31", of: rule(interval: 3)), "2026-04-30")
        let leap = rule(start: "2024-02-29", unit: .year)
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2024-02-29", of: leap), "2025-02-28")
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2027-02-28", of: leap), "2028-02-29")
        XCTAssertEqual(LedgerRecurringSchedule.period(after: "2025-12-01", of: rule()), "2026-01-31")
    }

    func testDueStopsAtTheEndDateAndWhilePaused() {
        var bill = rule(next: "2026-02-28", until: "2026-03-31")
        XCTAssertEqual(LedgerRecurringSchedule.due(bill, today: "2026-12-01"), ["2026-02-28", "2026-03-31"])
        XCTAssertEqual(LedgerRecurringSchedule.due(bill, today: "2026-02-27"), [])
        XCTAssertFalse(LedgerRecurringSchedule.isFinished(bill))
        bill.paused = true
        XCTAssertEqual(LedgerRecurringSchedule.due(bill, today: "2026-12-01"), [])
        bill.next = "2026-04-30"
        XCTAssertTrue(LedgerRecurringSchedule.isFinished(bill))
    }

    func testDueRecordsAreOldestFirstAndCapped() {
        let daily = rule(id: "b", start: "2025-01-01", unit: .day), monthly = rule(id: "a", start: "2025-01-02")
        let records = LedgerRecurringSchedule.dueRecords([daily, monthly], today: "2026-01-01")
        XCTAssertEqual(records.count, LedgerRecurringSchedule.maximumDue)
        XCTAssertEqual(records.prefix(3).map(\.ruleID), ["b", "a", "b"])
        XCTAssertEqual(records.map(\.period), records.map(\.period).sorted())
    }

    func testDatesAreStrict() {
        for bad in ["2026-02-30", "2026-2-03", "20260203", "", "2026-02-03x"] {
            XCTAssertNil(LedgerRecurringSchedule.date(bad), bad)
        }
        XCTAssertEqual(LedgerRecurringSchedule.date("2026-02-03").map(LedgerRecurringSchedule.text), "2026-02-03")
    }

    // MARK: File

    func testRuleSurvivesWritingAndReading() {
        var bill = rule(until: "2027-01-31")
        bill.name = #"房租 "A" \ 1"#
        bill.payee = "房东"
        bill.paused = true
        var file = LedgerRecurringFile()
        file.save(bill)
        XCTAssertEqual(LedgerRecurringFile(text: file.text).rules, [bill])
        XCTAssertEqual(file.text, #"""
        2026-01-31 custom "recurring" "3f2a9c1e" "房租 \"A\" \\ 1"
          every: "1 month"
          next: 2026-01-31
          until: 2027-01-31
          paused: TRUE
          amount: 3500.00 CNY
          from-account: Assets:Bank
          to-account: Expenses:Rent
          payee: "房东"

        """#)
    }

    func testEditsLeaveTheRestOfTheFileAlone() throws {
        let text = """
        ; my bills
        2026-01-05 custom "recurring" "a" "Gym"
          every: "1 month"
          amount: 1,200 CNY ; yearly plan
          from-account: Assets:Bank
          to-account: Expenses:Gym
          note: "kept"

        ; between
        2026-01-06 custom "recurring" "broken"
          every: "sometimes"

        2026-01-07 custom "budget" "Expenses:Food" 1 CNY
        """
        var file = LedgerRecurringFile(text: text.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(file.unreadableCount, 1)
        XCTAssertEqual(file.rules.map(\.amount), ["1200"])
        XCTAssertEqual(file.rules.map(\.next), ["2026-01-05"])
        try file.advance(id: "a", past: "2026-01-05")
        XCTAssertEqual(file.rules.first?.next, "2026-02-05")
        for kept in ["; my bills\n", "  note: \"kept\"\n", "; between\n", "  every: \"sometimes\"\n", "custom \"budget\""] {
            XCTAssertTrue(file.text.contains(kept), kept)
        }
        file.remove(id: "a")
        XCTAssertEqual(file.rules, [])
        XCTAssertTrue(file.text.hasPrefix("; my bills\n"))
        XCTAssertTrue(file.text.contains("; between\n2026-01-06 custom"))
    }

    func testAPeriodIsNeverAdvancedTwice() throws {
        var file = LedgerRecurringFile()
        file.save(rule())
        try file.advance(id: "3f2a9c1e", past: "2026-01-31")
        XCTAssertThrowsError(try file.advance(id: "3f2a9c1e", past: "2026-01-31"))
        XCTAssertThrowsError(try file.advance(id: "gone", past: "2026-01-31"))
    }

    func testValidation() {
        XCTAssertNoThrow(try rule().validate())
        let broken: [(inout LedgerRecurringRule) -> Void] = [
            { $0.name = " " }, { $0.amount = "0" }, { $0.amount = "-1" }, { $0.toAccount = $0.fromAccount },
            { $0.toAccount = "" }, { $0.currency = "" }, { $0.interval = 0 }, { $0.next = "x" }, { $0.until = "2025-01-01" },
        ]
        for (index, change) in broken.enumerated() {
            var bill = rule()
            change(&bill)
            XCTAssertThrowsError(try bill.validate(), "\(index)")
        }
    }

    func testKindFollowsTheAccounts() {
        XCTAssertEqual(LedgerRecurringKind.of(from: "Assets:Bank", to: "Expenses:Rent"), .expense)
        XCTAssertEqual(LedgerRecurringKind.of(from: "Income:Salary", to: "Assets:Bank"), .income)
        XCTAssertEqual(LedgerRecurringKind.of(from: "Assets:Bank", to: "Liabilities:Card"), .transfer)
    }

    // MARK: Reminders and route

    func testReminderFiresOncePerDueDay() throws {
        let calendar = LedgerDateRange.calendar
        let noon = try XCTUnwrap(LedgerDateRange.parse("2026-03-10")).addingTimeInterval(12 * 3600)
        var overdue = rule(id: "a", start: "2026-03-01"), sameDay = rule(id: "b", start: "2026-04-01")
        let paused = { var bill = self.rule(id: "c", start: "2026-03-12"); bill.paused = true; return bill }()
        overdue.until = "2026-04-30"
        sameDay.until = "2026-04-30"
        let days = LedgerRecurringReminders.dueDays([overdue, sameDay, paused], today: "2026-03-10")
        XCTAssertEqual(days, ["2026-03-10": 1, "2026-04-01": 2])
        let reminders = LedgerRecurringReminders.contribution(days: days,
            time: .init(hour: 9, minute: 0), now: noon, calendar: calendar).occurrences
        // Overdue: tomorrow at 09:00; then both on 1 April, as one.
        XCTAssertEqual(reminders.map { LedgerDateRange.format($0.fireDate) }, ["2026-03-11", "2026-04-01"])
        XCTAssertTrue(reminders.allSatisfy { calendar.component(.hour, from: $0.fireDate) == 9 && $0.kind == .recurring })
        XCTAssertTrue(reminders[1].body.contains("2"))
        // Days read before the app was last open count as overdue now.
        let later = LedgerRecurringReminders.contribution(days: days, time: .init(hour: 9, minute: 0),
            now: noon.addingTimeInterval(40 * 86_400), calendar: calendar).occurrences
        XCTAssertEqual(later.map { LedgerDateRange.format($0.fireDate) }, ["2026-04-20"])
        XCTAssertTrue(later[0].body.contains("3"))
        XCTAssertFalse(reminders.contains { $0.body.contains("3500") || $0.body.contains("房租") })
        XCTAssertEqual(LedgerExternalRoute.parse(LedgerRecurringReminders.url), .recurring)
        XCTAssertTrue(LedgerExternalRoute.recurring.opensOverCurrentTab)
    }

    func testSettingsSavedBeforeRecurringStillLoad() throws {
        let old = Data(#"{"bookkeeping":{"isEnabled":true,"time":{"hour":21,"minute":0},"repeats":{"daily":{}}}}"#.utf8)
        let settings = try? JSONDecoder().decode(LedgerReminderSettings.self, from: old)
        XCTAssertEqual(settings?.recurring ?? .init(), LedgerRecurringReminderSettings())
    }

    // MARK: Repository

    /// Appends each entry's narration to main.bean, as the Go engine would.
    private actor AppendEngine: LocalLedgerEngine {
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            guard request.staging, request.path == "/api/ledger/append", let body = request.body else { return Data("{}".utf8) }
            let entry = try JSONDecoder().decode(LedgerTransactionEntry.self, from: JSONEncoder().encode(body))
            let url = URL(fileURLWithPath: request.workspaceRoot).appendingPathComponent(request.entrypoint)
            var text = try String(contentsOf: url, encoding: .utf8)
            text += "; \(entry.date) \(entry.narration) \(entry.postings[1].amount ?? "")\n"
            try Data(text.utf8).write(to: url)
            return Data(#"{"ok":true}"#.utf8)
        }
    }

    private func repository() async throws -> LocalLedgerRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Recurring-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: AppendEngine(), validator: { _, _ in })
        return catalog.repository(for: try await catalog.create(name: "Recurring fixture"))
    }

    func testRulesAreWrittenIncludedAndRecordedInOneChange() async throws {
        let repository = try await repository()
        let empty = try await repository.recurringRules()
        XCTAssertEqual(empty.rules, [])
        let bill = rule()
        try await repository.editRecurring { $0.save(bill) }
        let saved = try await repository.recurringRules()
        XCTAssertEqual(saved.rules, [bill])
        XCTAssertNotEqual(saved.revisionID, empty.revisionID)
        let main = try await repository.readFile(path: "main.bean")
        XCTAssertTrue(main.text.contains(#"include "beanpilot/index.bean""#))
        let index = try await repository.readFile(path: "beanpilot/index.bean")
        XCTAssertTrue(index.text.contains(#"include "recurring.bean""#))

        // Two periods, the second with a corrected amount.
        let records = [
            LedgerRecurringRecord(ruleID: bill.id, period: "2026-01-31", date: "2026-01-31", amount: "3500.00"),
            LedgerRecurringRecord(ruleID: bill.id, period: "2026-02-28", date: "2026-03-01", amount: "3600"),
        ]
        let preview = try await repository.prepareRecurring(records)
        let unconfirmed = try await repository.recurringRules()
        XCTAssertEqual(unconfirmed.rules, [bill])
        _ = try await repository.commitPrepared(preview)
        let recorded = try await repository.recurringRules()
        XCTAssertEqual(recorded.rules.map(\.next), ["2026-03-31"])
        let after = try await repository.readFile(path: "main.bean")
        XCTAssertTrue(after.text.contains("; 2026-01-31 房租 -3500.00\n; 2026-03-01 房租 -3600\n"))
        XCTAssertEqual(after.text.components(separatedBy: "include \"beanpilot/index.bean\"").count, 2)

        // The same page again: those periods are gone.
        do {
            _ = try await repository.prepareRecurring(records)
            XCTFail("A recorded period was prepared again")
        } catch { }
    }

    func testAFailedEditPublishesNothing() async throws {
        let repository = try await repository()
        let before = try await repository.recurringRules()
        do {
            try await repository.editRecurring { try $0.advance(id: "gone", past: "2026-01-31") }
            XCTFail("Advanced a rule that does not exist")
        } catch { }
        let after = try await repository.recurringRules()
        XCTAssertEqual(after, before)
    }

    func testTransactionCarriesTheRule() {
        let entry = LedgerRecurringRecord(ruleID: "3f2a9c1e", period: "2026-01-31", date: "2026-02-01", amount: "10").entry(rule())
        XCTAssertEqual(entry.date, "2026-02-01")
        XCTAssertEqual(entry.postings.map(\.account), ["Expenses:Rent", "Assets:Bank"])
        XCTAssertEqual(entry.postings.map(\.amount), ["10", "-10"])
        XCTAssertEqual(entry.metadata["recurring"], .string("3f2a9c1e"))
    }
}
