import Foundation

/// The portable part of the Pilot's voice input: the level history behind
/// the waveform, how dictated text joins what is already in the field, and the
/// timer text. The microphone and the recognizer live in
/// `LedgerAgentVoiceRecorder`, which only the app target compiles.

/// A rolling history of microphone levels, drawn as bars that slide left
/// continuously. A level is recorded every `interval`; the picture is a pure
/// function of the time it is drawn at, so a 60 fps redraw moves every bar by
/// a fraction of its pitch instead of jumping one whole slot per sample, and
/// the newest bar grows from nothing at the right edge while it is young.
struct LedgerVoiceWaveform: Equatable, Sendable {
    /// Seconds between two recorded levels.
    static let interval: TimeInterval = 0.05
    /// Quietest level the meter tells from silence, in dBFS: a quiet room
    /// sits below it, so it draws as a row of dots.
    static let floorDecibels: Float = -50
    /// The level drawn at full height. Speech at arm's length peaks around
    /// here, so the bars use the whole strip without being pinned to it.
    static let ceilingDecibels: Float = -10

    struct Sample: Equatable, Sendable {
        /// 0…1.
        let level: Double
        let time: TimeInterval
    }

    /// One bar of a frame.
    struct Bar: Equatable, Sendable {
        /// Seconds since the level was recorded.
        let age: TimeInterval
        /// 0…1, already scaled down while the bar is still growing in.
        let height: Double
        /// Distance from the right edge in units of `interval`.
        var slots: Double { age / LedgerVoiceWaveform.interval }
    }

    /// Enough for the widest dock, at the finest pitch, with room to spare.
    static let capacity = 240

    private(set) var samples: [Sample] = []

    mutating func append(level: Double, at time: TimeInterval) {
        samples.append(Sample(level: min(max(level, 0), 1), time: time))
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
    }

    mutating func reset() { samples = [] }

    /// The bars to draw at `now`, newest first, none older than `span`
    /// seconds (the width of the strip). Only the newest bar can be younger
    /// than one interval, and it is the one that grows.
    func bars(at now: TimeInterval, span: TimeInterval) -> [Bar] {
        var result: [Bar] = []
        for sample in samples.reversed() {
            let age = max(now - sample.time, 0)
            if age > span { break }
            let growth = min(age / Self.interval, 1)
            result.append(Bar(age: age, height: sample.level * growth))
        }
        return result
    }

    /// 0…1 for a power in dBFS: 0 at the floor, 1 at the ceiling, with a
    /// slight curve so the quiet end stays calm and speech has room to swell.
    static func level(decibels: Float) -> Double {
        guard decibels.isFinite else { return 0 }
        if decibels <= floorDecibels { return 0 }
        if decibels >= ceilingDecibels { return 1 }
        let linear = Double((decibels - floorDecibels) / (ceilingDecibels - floorDecibels))
        return pow(linear, 1.4)
    }

    /// The level of a block of samples: its RMS, in dBFS, through `level`.
    static func level(samples: UnsafeBufferPointer<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for value in samples { sum += value * value }
        let rms = (sum / Float(samples.count)).squareRoot()
        return level(decibels: rms > 0 ? 20 * log10(rms) : -.infinity)
    }
}

/// Dictated text and the field it goes into.
enum LedgerVoiceTranscript {
    /// The field after `transcript` is dictated after `base`: the two are
    /// joined with a space only where both sides are Latin or digits, since
    /// Chinese text takes none, and an empty transcript leaves `base` as it was.
    static func merged(base: String, transcript: String) -> String {
        let spoken = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return base }
        guard let last = base.last, let first = spoken.first else { return spoken }
        if last.isWhitespace || last.isNewline { return base + spoken }
        return base + (isWordLike(last) && isWordLike(first) ? " " : "") + spoken
    }

    /// The segments of one dictation, joined in the order they were said.
    ///
    /// A recognizer that reports its text in pieces punctuates each piece on
    /// its own, so the seam between two pieces can carry the same mark twice;
    /// the repeat is dropped. Spacing follows `merged`, plus one space after
    /// Latin sentence punctuation, where the next piece reads as a new
    /// sentence rather than the same word continuing.
    static func joined(_ segments: [String]) -> String {
        var text = ""
        for segment in segments {
            var spoken = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spoken.isEmpty else { continue }
            if let last = text.last, let first = spoken.first, last == first, last.isPunctuation {
                spoken.removeFirst()
                guard !spoken.isEmpty else { continue }
            }
            text += seam(after: text.last, before: spoken.first) + spoken
        }
        return text
    }

    private static func seam(after last: Character?, before first: Character?) -> String {
        guard let last, let first else { return "" }
        if last.isWhitespace || last.isNewline { return "" }
        guard isWordLike(first) else { return "" }
        return isWordLike(last) || (last.isASCII && last.isPunctuation) ? " " : ""
    }

    private static func isWordLike(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }

    /// m:ss for the recording timer; an hour or more reads h:mm:ss.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds), 0)
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// What the recognizer has heard in one recording, in the order it was said.
///
/// The recognizer reports its whole current hypothesis as a partial result and
/// revises it as more is said. It can also begin a new hypothesis in the
/// middle of a recording — after a pause, or when it drops audio it can no
/// longer hold — and from then on its partial results cover only what was said
/// after that point. Writing each partial over everything heard so far loses
/// the beginning of the dictation, so a partial that does not continue the
/// live hypothesis is kept as a segment of its own instead of replacing it.
struct LedgerVoiceAccumulator: Equatable, Sendable {
    /// The hypotheses the recognizer is done with, in the order they were said.
    private(set) var segments: [String] = []
    /// The hypothesis still being revised.
    private(set) var current = ""

    var transcript: String { LedgerVoiceTranscript.joined(segments + [current]) }

    /// The newest partial result of the live hypothesis.
    mutating func receive(_ partial: String) {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if current.isEmpty {
            current = text
            return
        }
        // A partial that only cuts the tail off the live hypothesis is the
        // recognizer revising mid-word: the longer text stays until it grows
        // again, so nothing already read vanishes from the screen.
        if current.hasPrefix(text) { return }
        if text.hasPrefix(current) || continues(text) {
            current = text
            return
        }
        // A new hypothesis: keep the one it replaced, in order.
        segments.append(current)
        current = text
    }

    /// The recognizer is done with the live hypothesis.
    mutating func finishSegment() {
        segments.append(current)
        current = ""
    }

    mutating func reset() {
        segments = []
        current = ""
    }

    /// Whether `text` is the live hypothesis with its tail revised, rather
    /// than a different one: a revision re-decodes the same audio, so it keeps
    /// at least half of what was already heard. A new sentence that happens to
    /// begin with the same word (然后, 我, 还有) shares only a character or two
    /// and is a segment of its own.
    private func continues(_ text: String) -> Bool {
        var shared = 0
        for (mine, theirs) in zip(current, text) {
            guard mine == theirs else { break }
            shared += 1
        }
        return shared > 0 && shared * 2 >= current.count
    }
}
