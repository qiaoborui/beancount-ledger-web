import Foundation
import XCTest
@testable import LedgerMobile

/// The Mac's history popover: sections by date, search, the short time
/// beside a name, and the keyboard's walk through the rows.
final class LedgerAgentHistoryListingTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// Thursday 2026-11-19, 15:30.
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 15, minute: 30))!

    private static func day(_ offset: Int, hour: Int = 12) -> Date {
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: now)!)
        return calendar.date(byAdding: .hour, value: hour, to: start)!
    }

    private static func record(_ question: String, _ date: Date, answer: String? = nil) -> LedgerAgentSavedConversation {
        var messages = [LedgerAgentSavedConversation.Message(role: "user", text: question)]
        if let answer { messages.append(.init(role: "assistant", text: answer)) }
        return LedgerAgentSavedConversation(id: UUID(), createdAt: date, updatedAt: date, messages: messages)
    }

    private func listing(_ items: [LedgerAgentSavedConversation], query: String = "") -> LedgerAgentHistoryListing {
        LedgerAgentHistoryListing(items, query: query, now: Self.now, calendar: Self.calendar)
    }

    func testSectionsByDateWithThisMonthFoldedIntoEarlier() {
        var pinned = Self.record("年度预算", Self.day(-90))
        pinned.pinnedAt = Self.day(-2)
        let items = [
            Self.record("早上的咖啡", Self.day(0, hour: 9)),
            Self.record("午饭花了多少", Self.day(0, hour: 13)),
            pinned,
            Self.record("昨天的打车", Self.day(-1)),
            Self.record("周末超市", Self.day(-4)),
            Self.record("月初房租", Self.day(-12)),
            Self.record("去年年终奖", Self.day(-400)),
        ]
        let result = listing(items)
        XCTAssertEqual(result.groups.map(\.section), [.pinned, .today, .yesterday, .week, .earlier])
        XCTAssertEqual(result.groups.map { $0.items.map(\.title) },
                       [["年度预算"], ["午饭花了多少", "早上的咖啡"], ["昨天的打车"], ["周末超市"], ["月初房租", "去年年终奖"]])
        XCTAssertEqual(result.order.count, 7)
        XCTAssertTrue(result.hasHistory)
    }

    func testEmptySectionsAreLeftOut() {
        let result = listing([Self.record("只有今天", Self.day(0))])
        XCTAssertEqual(result.groups.map(\.section), [.today])
        XCTAssertTrue(listing([]).isEmpty)
        XCTAssertFalse(listing([]).hasHistory)
    }

    func testSearchFiltersByTitleAndMessagesAndKeepsSections() {
        let items = [
            Self.record("十月餐饮", Self.day(0), answer: "共 812 元。"),
            Self.record("房租提醒", Self.day(-1)),
            Self.record("Taxi receipts", Self.day(-20)),
        ]
        XCTAssertEqual(listing(items, query: "餐饮").order, [items[0].id])
        XCTAssertEqual(listing(items, query: "812").order, [items[0].id])
        XCTAssertEqual(listing(items, query: "  taxi ").groups.map(\.section), [.earlier])
        let none = listing(items, query: "旅行")
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(none.hasHistory, "no match is not the same as no history")
        XCTAssertEqual(listing(items, query: "   ").order.count, 3)
    }

    func testTimeStyleFollowsHowLongAgo() {
        func style(_ date: Date) -> LedgerAgentHistoryListing.TimeStyle {
            LedgerAgentHistoryListing.timeStyle(of: date, now: Self.now, calendar: Self.calendar)
        }
        XCTAssertEqual(style(Self.day(0, hour: 8)), .time)
        XCTAssertEqual(style(Self.day(-1, hour: 23)), .time)
        XCTAssertEqual(style(Self.day(-2)), .weekday)
        XCTAssertEqual(style(Self.day(-7, hour: 1)), .weekday)
        XCTAssertEqual(style(Self.day(-8)), .monthDay)
        XCTAssertEqual(style(Self.day(-320)), .monthDay)
        XCTAssertEqual(style(Self.day(-330)), .date)
    }

    func testShortTimeUsesTheLocalesPattern() {
        let locale = Locale(identifier: "zh_Hans_CN")
        let today = LedgerAgentHistoryListing.shortTime(of: Self.day(0, hour: 14).addingTimeInterval(5 * 60),
                                                        now: Self.now, calendar: Self.calendar, locale: locale)
        XCTAssertTrue(today.contains("05"), today)
        let lastYear = LedgerAgentHistoryListing.shortTime(of: Self.day(-400), now: Self.now,
                                                           calendar: Self.calendar, locale: locale)
        XCTAssertTrue(lastYear.contains("2025"), lastYear)
        let thisYear = LedgerAgentHistoryListing.shortTime(of: Self.day(-30), now: Self.now,
                                                           calendar: Self.calendar, locale: locale)
        XCTAssertFalse(thisYear.contains("2026"), thisYear)
    }

    func testKeyboardStepsStopAtTheEnds() {
        let a = UUID(), b = UUID(), c = UUID()
        let order = [a, b, c]
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: nil, by: 1, in: order), a)
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: nil, by: -1, in: order), c)
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: a, by: 1, in: order), b)
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: a, by: -1, in: order), a)
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: c, by: 1, in: order), c)
        XCTAssertEqual(LedgerAgentHistoryListing.step(from: UUID(), by: 1, in: order), a)
        XCTAssertNil(LedgerAgentHistoryListing.step(from: a, by: 1, in: []))
    }

    func testColumnContentMarksTheCurrentRunningAndUnwrittenRows() {
        var unwritten = Self.record("午饭改分类", Self.day(0, hour: 12), answer: "已改好，等你确认。")
        unwritten.unwrittenChange = true
        let current = Self.record("房租对一下", Self.day(0, hour: 14), answer: "房租已对上。")
        let running = Self.record("记一张小票", Self.day(-1))
        var pinned = Self.record("年度预算", Self.day(-40))
        pinned.pinnedAt = Self.day(-3)
        let content = LedgerAgentHistoryColumnContent(
            [unwritten, current, running, pinned], query: "", current: current.id, running: [running.id],
            now: Self.now, calendar: Self.calendar, locale: Locale(identifier: "zh_Hans_CN"))
        XCTAssertEqual(content.total, 4)
        XCTAssertEqual(content.groups.map(\.section), [.pinned, .today, .yesterday])
        XCTAssertEqual(content.order, [pinned.id, current.id, unwritten.id, running.id])
        let rows = Dictionary(uniqueKeysWithValues: content.groups.flatMap(\.entries).map { ($0.id, $0) })
        XCTAssertEqual(rows[current.id]?.current, true)
        XCTAssertEqual(rows[current.id]?.preview, "房租已对上。")
        XCTAssertEqual(rows[unwritten.id]?.unwritten, true)
        XCTAssertEqual(rows[running.id]?.running, true)
        XCTAssertEqual(rows[pinned.id]?.pinned, true)
        XCTAssertEqual(rows.values.filter(\.current).count, 1)

        let none = LedgerAgentHistoryColumnContent([current], query: "旅行", current: current.id, running: [],
                                                   now: Self.now, calendar: Self.calendar)
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(none.hasHistory)
        XCTAssertFalse(LedgerAgentHistoryColumnContent.empty.hasHistory)
    }

    func testCursorStartsOnTheConversationOnScreenUnlessSearching() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(LedgerAgentHistoryListing.initialCursor(current: b, searching: false, in: [a, b]), b)
        XCTAssertEqual(LedgerAgentHistoryListing.initialCursor(current: b, searching: true, in: [a, b]), a)
        XCTAssertEqual(LedgerAgentHistoryListing.initialCursor(current: UUID(), searching: false, in: [a, b]), a)
        XCTAssertNil(LedgerAgentHistoryListing.initialCursor(current: a, searching: false, in: []))
    }
}
