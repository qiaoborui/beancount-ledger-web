import Foundation
import XCTest
@testable import LedgerMobile

/// The Pilot's voice input: the sliding waveform, the level meter and how
/// dictated text joins the field.
final class LedgerAgentVoiceTests: XCTestCase {
    // MARK: Waveform

    func testNewestBarGrowsFromTheRightEdge() {
        var wave = LedgerVoiceWaveform()
        wave.append(level: 0.8, at: 10)

        let born = wave.bars(at: 10, span: 1)
        XCTAssertEqual(born.count, 1)
        XCTAssertEqual(born[0].height, 0, accuracy: 1e-9)
        XCTAssertEqual(born[0].slots, 0, accuracy: 1e-9)

        let half = wave.bars(at: 10 + LedgerVoiceWaveform.interval / 2, span: 1)
        XCTAssertEqual(half[0].height, 0.4, accuracy: 1e-9)
        XCTAssertEqual(half[0].slots, 0.5, accuracy: 1e-9)

        let grown = wave.bars(at: 10 + LedgerVoiceWaveform.interval * 3, span: 1)
        XCTAssertEqual(grown[0].height, 0.8, accuracy: 1e-9)
        XCTAssertEqual(grown[0].slots, 3, accuracy: 1e-9)
    }

    func testBarsSlideContinuouslyBetweenSamples() {
        var wave = LedgerVoiceWaveform()
        wave.append(level: 0.5, at: 0)
        // The same bar a frame later is a fraction of a slot further left.
        let a = wave.bars(at: 1.000, span: 5)[0].slots
        let b = wave.bars(at: 1.0 + 1.0 / 60, span: 5)[0].slots
        XCTAssertEqual(b - a, (1.0 / 60) / LedgerVoiceWaveform.interval, accuracy: 1e-9)
        XCTAssertLessThan(b - a, 1)
    }

    func testBarsAreNewestFirstAndStopAtTheSpan() {
        var wave = LedgerVoiceWaveform()
        for index in 0..<10 { wave.append(level: Double(index) / 10, at: Double(index) * LedgerVoiceWaveform.interval) }
        let now = 9 * LedgerVoiceWaveform.interval
        let all = wave.bars(at: now, span: 10)
        XCTAssertEqual(all.map(\.age), all.map(\.age).sorted())
        XCTAssertEqual(all.count, 10)
        // Only the samples within 3 intervals of now remain.
        let few = wave.bars(at: now, span: 3 * LedgerVoiceWaveform.interval + 1e-9)
        XCTAssertEqual(few.count, 4)
    }

    func testHistoryIsBoundedAndLevelsClamped() {
        var wave = LedgerVoiceWaveform()
        for index in 0..<(LedgerVoiceWaveform.capacity + 50) { wave.append(level: 7, at: Double(index)) }
        XCTAssertEqual(wave.samples.count, LedgerVoiceWaveform.capacity)
        XCTAssertEqual(wave.samples.last?.level, 1)
        wave.append(level: -3, at: 1_000)
        XCTAssertEqual(wave.samples.last?.level, 0)
        wave.reset()
        XCTAssertTrue(wave.samples.isEmpty)
    }

    // MARK: Level

    func testLevelFromDecibels() {
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: -80), 0)
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: -.infinity), 0)
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: .nan), 0)
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: LedgerVoiceWaveform.floorDecibels), 0)
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: LedgerVoiceWaveform.ceilingDecibels), 1)
        XCTAssertEqual(LedgerVoiceWaveform.level(decibels: 6), 1)
        // A quiet room stays at dots; speech is well clear of them.
        XCTAssertLessThan(LedgerVoiceWaveform.level(decibels: -46), 0.125)
        let speech = LedgerVoiceWaveform.level(decibels: -30)
        XCTAssertGreaterThan(speech, 0.3)
        XCTAssertGreaterThan(LedgerVoiceWaveform.level(decibels: -20), speech)
        XCTAssertLessThan(LedgerVoiceWaveform.level(decibels: -20), 1)
    }

    func testLevelOfSamples() {
        let silence = [Float](repeating: 0, count: 512)
        XCTAssertEqual(silence.withUnsafeBufferPointer { LedgerVoiceWaveform.level(samples: $0) }, 0)
        XCTAssertEqual([Float]().withUnsafeBufferPointer { LedgerVoiceWaveform.level(samples: $0) }, 0)
        let full = [Float](repeating: 1, count: 512)
        XCTAssertEqual(full.withUnsafeBufferPointer { LedgerVoiceWaveform.level(samples: $0) }, 1, accuracy: 1e-9)
        // A square wave at 0.05 of full scale sits at −26 dBFS.
        let quiet = [Float](repeating: 0.05, count: 512)
        XCTAssertEqual(quiet.withUnsafeBufferPointer { LedgerVoiceWaveform.level(samples: $0) },
                       LedgerVoiceWaveform.level(decibels: -26.0206), accuracy: 1e-4)
    }

    // MARK: Transcript

    func testMergedJoinsOnlyLatinWithASpace() {
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "", transcript: "上个月餐饮花了多少"), "上个月餐饮花了多少")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "帮我查", transcript: "上个月餐饮"), "帮我查上个月餐饮")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "check", transcript: "March spending"), "check March spending")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "查 PR", transcript: "123"), "查 PR 123")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "Uber", transcript: "打车"), "Uber打车")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "第一行\n", transcript: "第二行"), "第一行\n第二行")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "a ", transcript: "b"), "a b")
    }

    func testMergedWithNothingSaidKeepsTheField() {
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "草稿", transcript: ""), "草稿")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "草稿", transcript: "  \n"), "草稿")
        XCTAssertEqual(LedgerVoiceTranscript.merged(base: "", transcript: "  你好 "), "你好")
    }

    // MARK: Segments

    func testJoinedKeepsTheSegmentsInOrder() {
        XCTAssertEqual(LedgerVoiceTranscript.joined(["上个月餐饮花了多少", "还有打车"]),
                       "上个月餐饮花了多少还有打车")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["第一句。", "第二句。", "第三句。"]),
                       "第一句。第二句。第三句。")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["Check March spending.", "And food"]),
                       "Check March spending. And food")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["Uber", "打车"]), "Uber打车")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["查 PR", "123"]), "查 PR 123")
    }

    func testJoinedSkipsEmptySegmentsAndRepeatedPunctuation() {
        XCTAssertEqual(LedgerVoiceTranscript.joined([]), "")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["", "  \n", "你好"]), "你好")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["你好。", "。再见"]), "你好。再见")
        XCTAssertEqual(LedgerVoiceTranscript.joined(["你好，", "，再见"]), "你好，再见")
    }

    func testAccumulatorFollowsOneHypothesis() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("上个月")
        heard.receive("上个月餐饮")
        heard.receive("上个月餐饮花了多少")
        XCTAssertEqual(heard.transcript, "上个月餐饮花了多少")
        heard.finishSegment()
        XCTAssertEqual(heard.transcript, "上个月餐饮花了多少")
        heard.receive("还有打车")
        XCTAssertEqual(heard.transcript, "上个月餐饮花了多少还有打车")
    }

    func testAccumulatorKeepsTheTextBeforeTheRecognizerStartsANewHypothesis() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("我昨天买了咖啡和面包还有牛奶")
        // The recognizer dropped the audio it could hold and now reports only
        // the new hypothesis; what came before must stay.
        heard.receive("今天下午开会")
        XCTAssertEqual(heard.transcript, "我昨天买了咖啡和面包还有牛奶今天下午开会")
        heard.receive("今天下午开会讨论预算")
        XCTAssertEqual(heard.transcript, "我昨天买了咖啡和面包还有牛奶今天下午开会讨论预算")
    }

    func testAccumulatorKeepsTheVisibleTextWhenAPartialShrinks() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("帮我查上个月")
        heard.receive("帮我查")
        XCTAssertEqual(heard.transcript, "帮我查上个月")
        heard.receive("帮我查上个月餐饮")
        XCTAssertEqual(heard.transcript, "帮我查上个月餐饮")
    }

    func testAccumulatorRevisesTheTailWithoutDuplicating() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("上个月餐饮花了三百")
        heard.receive("上个月餐饮花了300")
        XCTAssertEqual(heard.transcript, "上个月餐饮花了300")
    }

    func testAccumulatorKeepsTheEarlierSentenceWhenTheNextStartsWithTheSameWord() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("然后买了咖啡和面包")
        // The next sentence begins the same way, so its first partials share a
        // prefix with the live hypothesis; none of it may be read as a
        // revision of the sentence already heard.
        heard.receive("然后")
        heard.receive("然后打")
        heard.receive("然后打车回家")
        XCTAssertEqual(heard.transcript, "然后买了咖啡和面包然后打车回家")
    }

    func testAccumulatorKeepsTheEarlierSentenceStartingWithTheSameCharacter() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("我昨天买了咖啡和面包")
        heard.receive("我")
        heard.receive("我今")
        heard.receive("我今天下午开会")
        XCTAssertEqual(heard.transcript, "我昨天买了咖啡和面包我今天下午开会")
    }

    func testAccumulatorResetStartsWithNothingHeard() {
        var heard = LedgerVoiceAccumulator()
        heard.receive("你好")
        heard.finishSegment()
        heard.receive("再见")
        heard.reset()
        XCTAssertEqual(heard.transcript, "")
        heard.receive("新的")
        XCTAssertEqual(heard.transcript, "新的")
    }

    func testClock() {
        XCTAssertEqual(LedgerVoiceTranscript.clock(0), "0:00")
        XCTAssertEqual(LedgerVoiceTranscript.clock(3.9), "0:03")
        XCTAssertEqual(LedgerVoiceTranscript.clock(65), "1:05")
        XCTAssertEqual(LedgerVoiceTranscript.clock(3661), "1:01:01")
        XCTAssertEqual(LedgerVoiceTranscript.clock(-4), "0:00")
    }
}

#if os(iOS)
/// The recorder's start and cancel, without the microphone.
@MainActor
final class LedgerAgentVoiceRecorderTests: XCTestCase {
    /// A tap on the field starts a recording on touch-down and cancels it on
    /// lift, often before any task has run. The cancel must still apply: a
    /// recording that began behind the composer's back once replaced typed
    /// text with the field's earlier contents when it was sent.
    func testCancelRightAfterStartStopsTheRecording() async throws {
        let recorder = LedgerAgentVoiceRecorder()
        recorder.start()
        XCTAssertEqual(recorder.phase, .starting)

        recorder.cancel()
        XCTAssertEqual(recorder.phase, .idle)

        // The opening that was under way gives up instead of recording.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertFalse(recorder.isActive)
    }
}
#endif
