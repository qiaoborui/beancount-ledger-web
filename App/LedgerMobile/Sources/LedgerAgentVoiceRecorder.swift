#if os(iOS)
import AVFoundation
import Foundation
import os
import Speech

/// The microphone behind the Pilot's voice input: records, writes the
/// levels the waveform draws, and turns speech into text as it is spoken.
/// Recognition runs on the device whenever the language has an on-device
/// model, so what is said about money does not leave the phone; for a
/// language without one the system's own recognizer is used.
///
/// A recording runs as a series of segments, each with its own recognition
/// request: a recognizer holds only about a minute of one request's audio and
/// begins dropping it after that, so a long dictation is split at a pause and
/// its segments are joined in the order they were said. Nothing is kept: the
/// audio goes to the recognizer and is dropped, and only the text reaches the
/// composer, where it is edited before it is sent.
@MainActor
final class LedgerAgentVoiceRecorder: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording, finishing }

    enum Failure: Equatable {
        case microphoneDenied
        case speechDenied
        case unavailable
        case engine
        /// The recognizer kept dying, so listening stopped; what it heard is
        /// still in the field.
        case interrupted

        var message: String {
            switch self {
            case .microphoneDenied: String(localized: "没有麦克风权限，请在系统设置里允许 BeanPilot 使用麦克风")
            case .speechDenied: String(localized: "没有语音识别权限，请在系统设置里允许 BeanPilot 使用语音识别")
            case .unavailable: String(localized: "这台设备暂时无法识别语音")
            case .engine: String(localized: "无法开始录音，请稍后再试")
            case .interrupted: String(localized: "语音识别反复中断，已经识别出的文字已保留")
            }
        }

        /// The fix is in Settings, so the message offers to open it.
        var opensSettings: Bool { self == .microphoneDenied || self == .speechDenied }
    }

    @Published private(set) var phase: Phase = .idle
    /// What the recognizer has heard so far, the whole recording's text.
    @Published private(set) var transcript = ""
    @Published private(set) var failure: Failure?
    /// Said while a long recording is being kept together: it was split into
    /// segments, which are joined in order, so nothing already said is lost.
    @Published private(set) var notice: String?

    /// Read by the waveform's own 60 fps timeline; not published, so a new
    /// level redraws the strip and nothing else.
    let levels = VoiceLevels()
    /// `systemUptime` when recording began.
    private(set) var startedUptime: TimeInterval = 0

    var isActive: Bool { phase != .idle }

    /// One recognition request holds only about a minute of audio. A segment
    /// this long is split at the next pause, well before that limit.
    private static let segmentLimit: TimeInterval = 45
    /// No new result for this long is a pause, the only place a segment may
    /// be split without cutting a word in two.
    private static let pauseGap: TimeInterval = 1.0
    /// A segment that ends sooner than this heard nothing: the recognizer is
    /// failing rather than the user pausing.
    private static let stalledSegment: TimeInterval = 0.6
    /// This many failed segments in a row and the recognizer is not coming back.
    private static let stalledLimit = 5

    /// The engine and the audio session, driven on a queue of their own:
    /// activating the session and starting or stopping the engine block for
    /// tens to hundreds of milliseconds, which on the main thread froze the
    /// page under the finger (a press on the field starts a recording).
    private let audio = Audio()
    /// What the audio thread appends to, swapped whole at each split.
    private let feed = Feed()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var heard = LedgerVoiceAccumulator()
    private var generation = 0
    /// Counts starts, so an opening that a cancel overtook stops there.
    private var attempt = 0
    private var gotFinal = false
    private var segmentStartedUptime: TimeInterval = 0
    private var lastResultUptime: TimeInterval = 0
    private var stalledSegments = 0
    private var rotation: Task<Void, Never>?
    private var interruption: NSObjectProtocol?

    /// A level history shared with the audio thread.
    final class VoiceLevels: @unchecked Sendable {
        private let storage = OSAllocatedUnfairLock(initialState: LedgerVoiceWaveform())

        func append(level: Double, at time: TimeInterval) {
            storage.withLock { $0.append(level: level, at: time) }
        }

        func reset() { storage.withLock { $0.reset() } }

        func snapshot() -> LedgerVoiceWaveform { storage.withLock { $0 } }
    }

    // MARK: Start

    /// Begins recording; `failure` says why it could not. A no-op while a
    /// recording is already under way.
    ///
    /// The recording is `.starting` when this returns, so a `cancel()` or
    /// `finish()` right after it always applies. Started from a `Task`, the
    /// phase stayed idle until the task ran: a tap on the field cancelled
    /// nothing, the recording began anyway behind a composer that thought
    /// voice was over, and sending then wrote the text from before the tap
    /// over what had been typed.
    func start() {
        guard phase == .idle else { return }
        attempt += 1
        let attempt = attempt
        phase = .starting
        failure = nil
        notice = nil
        transcript = ""
        gotFinal = false
        heard.reset()
        stalledSegments = 0
        levels.reset()
        Task { await open(attempt: attempt) }
    }

    /// This start is still the one under way: no cancel, finish or newer
    /// start came while it waited.
    private func current(_ attempt: Int) -> Bool {
        attempt == self.attempt && phase == .starting
    }

    private func open(attempt: Int) async {
        if let denied = await Self.authorize() {
            if current(attempt) { fail(denied) }
            return
        }
        // The user let go or cancelled while the permission sheet was up.
        guard current(attempt) else { return }
        guard let recognizer = Self.recognizer(), recognizer.isAvailable else {
            fail(.unavailable)
            return
        }
        do {
            try await audio.open(tap: Self.tapBlock(Tap(feed: feed, levels: levels)))
        } catch {
            // A cancel while opening has already torn down.
            if current(attempt) {
                audio.close()
                teardown()
                fail(.engine)
            }
            return
        }
        // Let go or cancelled while the microphone was opening.
        guard current(attempt) else {
            // The teardown's deactivation ran while the engine was still
            // running and did not take: ask again once it has stopped.
            audio.close()
            audio.deactivate()
            return
        }
        begin(recognizer: recognizer)
        phase = .recording
    }

    /// The microphone is open: listen.
    private func begin(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
        startSegment()
        startedUptime = ProcessInfo.processInfo.systemUptime
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(),
            queue: .main) { [weak self] _ in
            // A call or Siri took the microphone: keep what was heard.
            Task { @MainActor in _ = await self?.finish() }
        }
        startRotationTicker()
    }

    /// Opens the next request and task and points the tap at it. The old
    /// request's audio is ended so its segment can settle, but the engine and
    /// its tap keep running: the microphone is never closed between segments
    /// and no audio is lost at the seam.
    private func startSegment() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        generation += 1
        let generation = generation
        // Swap first: from here on the audio thread appends to the new
        // request, and the swap is the same locked step as an append.
        feed.attach(request)?.endAudio()
        // The old task's remaining results are not wanted: its segment was
        // committed when it ended.
        let previous = task
        previous?.cancel()
        task = recognizer.recognitionTask(
            with: request, resultHandler: Self.resultHandler(for: self, generation: generation))
        gotFinal = false
        let now = ProcessInfo.processInfo.systemUptime
        segmentStartedUptime = now
        lastResultUptime = now
    }

    // MARK: Finish

    /// Ends the recording and returns its text, waiting a moment for the
    /// recognizer to settle the last words.
    func finish() async -> String {
        guard phase == .recording || phase == .starting else { return transcript }
        if phase == .starting {
            // Still waiting on a permission sheet: nothing was recorded.
            phase = .idle
            return transcript
        }
        phase = .finishing
        rotation?.cancel()
        audio.close()
        feed.attach(nil)?.endAudio()
        let deadline = Date().addingTimeInterval(1.2)
        while !gotFinal, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        let text = transcript
        notice = nil
        teardown()
        return text
    }

    /// Drops the recording and its text.
    func cancel() {
        guard phase != .idle else { return }
        rotation?.cancel()
        if phase == .recording || phase == .finishing { audio.close() }
        task?.cancel()
        heard.reset()
        transcript = ""
        notice = nil
        teardown()
    }

    func dismissFailure() { failure = nil }

    private func fail(_ failure: Failure) {
        self.failure = failure
        phase = .idle
    }

    /// The recognizer keeps ending segments the moment they start: it is not
    /// coming back, so stop listening and keep what was heard.
    private func giveUp() {
        audio.close()
        heard.finishSegment()
        transcript = heard.transcript
        notice = nil
        teardown()
        failure = .interrupted
    }

    private func teardown() {
        rotation?.cancel()
        rotation = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        task?.cancel()
        task = nil
        recognizer = nil
        feed.attach(nil)?.endAudio()
        audio.deactivate()
        phase = .idle
    }

    /// One result from the recognizer. `generation` says which segment it is
    /// for: a cancelled task still reports once, and its text is not wanted.
    private func received(text: String?, final: Bool, generation: Int) {
        guard generation == self.generation, phase == .recording || phase == .finishing else { return }
        if let text {
            heard.receive(text)
            transcript = heard.transcript
        }
        lastResultUptime = ProcessInfo.processInfo.systemUptime
        guard final else { return }
        let heardNothing = heard.current.isEmpty
        let age = lastResultUptime - segmentStartedUptime
        heard.finishSegment()
        transcript = heard.transcript
        guard phase == .recording else {
            // `finish()` ended the audio and is waiting for exactly this.
            gotFinal = true
            return
        }
        // The recognizer ended the segment on its own — a pause, or the end
        // of what one request can hold. Keep what it heard and listen on.
        stalledSegments = heardNothing && age < Self.stalledSegment ? stalledSegments + 1 : 0
        guard stalledSegments < Self.stalledLimit else {
            giveUp()
            return
        }
        if age >= Self.segmentLimit {
            notice = String(localized: "语音较长，已自动分段，前面的内容不会丢")
        }
        startSegment()
    }

    /// Splits a segment that is approaching what one recognizer request can
    /// hold, at a pause so no word is cut in two.
    private func splitIfLong() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - segmentStartedUptime >= Self.segmentLimit else { return }
        guard now - lastResultUptime >= Self.pauseGap else {
            // Still talking: asking for a pause is kinder than cutting a word.
            notice = String(localized: "语音较长，停顿一下就会自动分段，已经说出的文字不会丢")
            return
        }
        notice = String(localized: "语音较长，已自动分段，前面的内容不会丢")
        heard.finishSegment()
        transcript = heard.transcript
        startSegment()
    }

    private func startRotationTicker() {
        rotation?.cancel()
        rotation = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.phase == .recording else { return }
                self.splitIfLong()
            }
        }
    }

    // MARK: Off the main actor
    //
    // The audio thread and the recognizer's queue call back here. Closures
    // formed inside a main-actor method would be main-actor isolated and trap
    // when called from there, so every callback is built in a nonisolated
    // function.

    /// The request the audio thread appends to. A split swaps it as one step
    /// under the same lock an append takes, so a buffer is neither dropped
    /// between two segments nor heard twice at the seam.
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?

        /// Points the feed at `next` and returns the request it replaced.
        func attach(_ next: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
            lock.lock()
            defer { lock.unlock() }
            let previous = request
            request = next
            return previous
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            defer { lock.unlock() }
            request?.append(buffer)
        }
    }

    /// Feeds the recognizer and the waveform from the audio thread.
    private final class Tap: @unchecked Sendable {
        private let feed: Feed
        private let levels: VoiceLevels
        private var peak = 0.0
        private var last = ProcessInfo.processInfo.systemUptime

        init(feed: Feed, levels: VoiceLevels) {
            self.feed = feed
            self.levels = levels
        }

        func handle(_ buffer: AVAudioPCMBuffer) {
            feed.append(buffer)
            guard let channel = buffer.floatChannelData?[0] else { return }
            let level = LedgerVoiceWaveform.level(
                samples: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            peak = max(peak, level)
            let now = ProcessInfo.processInfo.systemUptime
            if now - last >= LedgerVoiceWaveform.interval {
                levels.append(level: peak, at: now)
                peak = 0
                last = now
            }
        }
    }

    /// The engine and the session, touched only on `queue`. One serial
    /// queue, so a close asked for before the next open runs before it.
    private final class Audio: @unchecked Sendable {
        private let engine = AVAudioEngine()
        private let queue = DispatchQueue(label: "ledger.agent.voice.audio", qos: .userInitiated)

        func open(tap: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) async throws {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                queue.async { [engine] in
                    do {
                        let session = AVAudioSession.sharedInstance()
                        // Not .measurement: that switches off the input's gain
                        // control, which leaves speech too quiet for the
                        // waveform to move.
                        try session.setCategory(.record, mode: .default, options: [.duckOthers])
                        try session.setActive(true, options: .notifyOthersOnDeactivation)
                        let input = engine.inputNode
                        let format = input.outputFormat(forBus: 0)
                        guard format.sampleRate > 0 else { throw CocoaError(.featureUnsupported) }
                        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
                        engine.prepare()
                        do {
                            try engine.start()
                        } catch {
                            input.removeTap(onBus: 0)
                            throw error
                        }
                        done.resume()
                    } catch {
                        done.resume(throwing: error)
                    }
                }
            }
        }

        /// Stops the engine and removes the tap; safe when neither is running.
        func close() {
            queue.async { [engine] in
                engine.inputNode.removeTap(onBus: 0)
                if engine.isRunning { engine.stop() }
            }
        }

        func deactivate() {
            queue.async {
                try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }
    }

    private nonisolated static func tapBlock(_ tap: Tap) -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { buffer, _ in tap.handle(buffer) }
    }

    private nonisolated static func resultHandler(
        for recorder: LedgerAgentVoiceRecorder, generation: Int
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak recorder] result, error in
            let text = result?.bestTranscription.formattedString
            // An error ends the task as surely as a final result: a silent
            // recording ends with "no speech detected".
            let final = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in recorder?.received(text: text, final: final, generation: generation) }
        }
    }

    private nonisolated static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Asks for what is missing, one permission at a time; nil when both are
    /// granted.
    /// Speech recognition and the microphone are both allowed already, so
    /// starting asks nothing of the user.
    static var isAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
            && AVAudioApplication.shared.recordPermission == .granted
    }

    private nonisolated static func authorize() async -> Failure? {
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined { speech = await requestSpeech() }
        guard speech == .authorized else { return .speechDenied }
        var microphone = AVAudioApplication.shared.recordPermission
        if microphone == .undetermined {
            microphone = await AVAudioApplication.requestRecordPermission() ? .granted : .denied
        }
        return microphone == .granted ? nil : .microphoneDenied
    }

    /// The app's language first: a Chinese interface listens for Mandarin
    /// whatever region the phone is set to.
    private static func recognizer() -> SFSpeechRecognizer? {
        let app = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        let wanted = app.hasPrefix("zh") ? Locale(identifier: "zh-CN") : Locale.current
        return SFSpeechRecognizer(locale: wanted) ?? SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    }
}
#endif
