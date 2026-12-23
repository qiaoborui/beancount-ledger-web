import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerDemoModeTests: XCTestCase {
    private var demoLedger: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("examples/demo-ledger")
    }

    private func day(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: text)!
    }

    /// The bundled ledger moved to a day in the middle of a month, and its seed.
    private func seeded(today: String = "2027-03-09") throws -> (LedgerDemoMode.Facts, LedgerDemoMode.Seed) {
        let copy = try LedgerDemoMode.prepare(from: demoLedger, today: day(today))
        defer { try? FileManager.default.removeItem(at: copy) }
        let texts = try LedgerDemoMode.ledgerTexts(in: copy)
        return (LedgerDemoMode.Facts(texts), LedgerDemoMode.seed(ledgerTexts: texts, now: day(today)))
    }

    func testFactsReadTheMovedLedger() throws {
        let (facts, _) = try seeded()
        XCTAssertEqual(facts.today, "2027-03-09")
        XCTAssertGreaterThan(facts.transactions.count, 1000)
        XCTAssertEqual(facts.months.count, 13, "a year moved off month boundaries spans 13 months")
        // Every transaction balances in CNY, the postings this reads.
        for transaction in facts.transactions where transaction.postings.count >= 2 && !transaction.narration.contains("定投") {
            XCTAssertEqual(transaction.postings.reduce(0) { $0 + $1.amount }, 0, accuracy: 0.001, transaction.narration)
        }
        XCTAssertFalse(facts.tagged("tokyo-trip").isEmpty)
        let lastWhole = facts.months[facts.months.count - 2]
        XCTAssertGreaterThan(facts.expenses(in: lastWhole), 5000)
        XCTAssertGreaterThan(facts.income(in: lastWhole), 20000)
    }

    func testSeedDecodesAndDrawsInFull() throws {
        let (_, seed) = try seeded()
        XCTAssertEqual(seed.conversations.count, 6)
        XCTAssertEqual(Set(seed.artifacts.map(\.id)), ["year-dashboard", "emergency-fund"])
        XCTAssertNotNil(seed.memory[LedgerAgentMemoryLayout.indexName])

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        for conversation in seed.conversations {
            let restored = try decoder.decode(LedgerAgentSavedConversation.self, from: encoder.encode(conversation))
            XCTAssertEqual(restored, conversation)
            XCTAssertEqual(restored.thread().activePath.map(\.role), [.user, .assistant], conversation.title)
            let reply = try XCTUnwrap(conversation.messages.last?.text)
            for fence in LedgerAgentVisualBlocksTests.fences(reply, language: "visual")
                + LedgerAgentVisualBlocksTests.fences(reply, language: "artifact") {
                XCTAssertEqual(LedgerAgentVisual.drops(json: fence), [], "\(conversation.title): \(fence.prefix(120))")
            }
            for case let .code(code) in LedgerAgentReplyText.segments(reply) {
                XCTFail("\(conversation.title) shows a block as code: \(code.prefix(120))")
            }
        }
        XCTAssertEqual(seed.conversations.filter { $0.pinnedAt != nil }.count, 1)
        XCTAssertNotNil(seed.conversations.last?.messages.last?.ask)

        for artifact in seed.artifacts {
            let data = try LedgerAgentArtifactRecord.encoder.encode(artifact)
            let record = try XCTUnwrap(LedgerAgentArtifactRecord.decode(data))
            let version = try XCTUnwrap(record.latest)
            // The reply that wrote it opens its own version.
            let conversation = try XCTUnwrap(seed.conversations.first { $0.id == version.conversationId })
            XCTAssertEqual(conversation.messages.last?.id, version.messageId)
            XCTAssertNotNil(LedgerAgentArtifactSpec(json: version.spec), artifact.id)
        }
        let html = try XCTUnwrap(seed.artifacts.first { $0.id == "emergency-fund" }?.latest?.spec)
        XCTAssertTrue(LedgerAgentArtifactSpec(json: html)?.isHTML == true)
    }

    func testSeedNumbersMatchTheLedger() throws {
        let (facts, seed) = try seeded()
        let months = facts.months.dropLast()
        let last = try XCTUnwrap(months.last)
        let spent = facts.expenses(in: last)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        let text = try XCTUnwrap(formatter.string(from: NSNumber(value: (spent * 100).rounded() / 100)))
        let comparison = try XCTUnwrap(seed.conversations.first { $0.pinnedAt != nil })
        XCTAssertTrue(comparison.messages[1].text.contains("**\(text) 元**"), comparison.messages[1].text.prefix(80).description)
    }

    /// A ranking works out its own shares; a share in the note shows twice.
    func testRankingsDoNotRepeatTheirShares() throws {
        let (_, seed) = try seeded()
        var rankings = 0
        for reply in seed.conversations.compactMap(\.messages.last?.text) {
            for fence in LedgerAgentVisualBlocksTests.fences(reply, language: "visual") {
                for case let .ranking(ranking) in LedgerAgentVisual(json: fence)?.blocks ?? [] {
                    rankings += 1
                    XCTAssertEqual(ranking.items.compactMap(\.note), [])
                }
            }
        }
        XCTAssertGreaterThan(rankings, 0)
    }

    func testNothingIsSeededWithoutHalfAYear() {
        let seed = LedgerDemoMode.seed(ledgerTexts: ["2026-01-05 * \"a\" \"b\"\n  Expenses:Food  1.00 CNY\n  Assets:Cash  -1.00 CNY\n"],
                                       now: day("2026-01-06"))
        XCTAssertTrue(seed.conversations.isEmpty)
        XCTAssertTrue(seed.artifacts.isEmpty)
    }
}
