import StoreKit
import XCTest
@testable import LedgerMobile

final class LedgerAssistantPurchaseSupportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: A wait that ends

    func testAnAnswerInTimeIsReturned() async {
        let answer = await ledgerAnswer(within: .seconds(5)) { 7 }
        XCTAssertEqual(answer, 7)
    }

    /// The work here ignores its cancellation, as a StoreKit call may.
    func testALateAnswerIsNotWaitedFor() async {
        let began = ContinuousClock.now
        let answer = await ledgerAnswer(within: .milliseconds(50)) {
            await withCheckedContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { done.resume(returning: 7) }
            }
        }
        XCTAssertNil(answer)
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(2))
    }

    // MARK: A late renewal

    func testARenewalThatIsOnMayBeAnHourLate() {
        let ended = now.addingTimeInterval(-600)
        XCTAssertEqual(LedgerSubscriptionGap.until(ended: ended, subscribed: false, graceEnds: nil, willRenew: true, now: now),
                       ended.addingTimeInterval(3600))
        XCTAssertNil(LedgerSubscriptionGap.until(ended: now.addingTimeInterval(-3601), subscribed: false, graceEnds: nil,
                                                 willRenew: true, now: now))
    }

    func testACancelledSubscriptionEndsAtItsEnd() {
        XCTAssertNil(LedgerSubscriptionGap.until(ended: now.addingTimeInterval(-1), subscribed: false, graceEnds: nil,
                                                 willRenew: false, now: now))
    }

    func testAGracePeriodCountsToItsEnd() {
        let end = now.addingTimeInterval(86_400)
        XCTAssertEqual(LedgerSubscriptionGap.until(ended: now.addingTimeInterval(-7200), subscribed: true, graceEnds: end,
                                                   willRenew: true, now: now), end)
    }

    // MARK: Failures

    func testCallingItOffNeedsNoMessage() {
        XCTAssertNil(LedgerPurchaseFailure.message(for: StoreKitError.userCancelled))
    }

    func testAFailureKeepsTheCodesOfItsCausesAndNothingElse() throws {
        let cause = NSError(domain: "AMSErrorDomain", code: 100, userInfo: [NSLocalizedDescriptionKey: "someone@example.com"])
        let error = StoreKitError.systemError(NSError(domain: "ASDErrorDomain", code: 500, userInfo: [NSUnderlyingErrorKey: cause]))
        XCTAssertEqual(LedgerPurchaseFailure.codes(of: error), ["ASDErrorDomain 500", "AMSErrorDomain 100"])
        let message = try XCTUnwrap(LedgerPurchaseFailure.message(for: error))
        XCTAssertTrue(message.contains("ASDErrorDomain 500"), message)
        XCTAssertFalse(message.contains("someone"), message)
    }

    // MARK: The record

    @MainActor
    func testTheRecordKeepsTheNewestLines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("purchase-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let log = LedgerPurchaseLog(url: directory.appendingPathComponent(LedgerPurchaseLog.fileName))
        XCTAssertNil(log.text())
        for index in 0 ..< LedgerPurchaseLog.maximumLines + 5 { log.record("event \(index)\nmore") }
        let lines = try XCTUnwrap(log.text()).split(separator: "\n")
        XCTAssertEqual(lines.count, LedgerPurchaseLog.maximumLines)
        XCTAssertTrue(lines[0].hasSuffix("event 5 more"), String(lines[0]))
        XCTAssertTrue(lines[lines.count - 1].hasSuffix("event \(LedgerPurchaseLog.maximumLines + 4) more"))
    }
}
