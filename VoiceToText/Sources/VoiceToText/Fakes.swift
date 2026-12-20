@preconcurrency import AVFoundation
import Synchronization
import VoiceToTextKit

/// A recorder with no microphone, for the self-test and snapshots. It
/// "opens" after `startDelay`, writes a small file, and reports a level.
nonisolated final class FakeRecorder: AudioRecording, @unchecked Sendable {
    var startDelay: Duration = .milliseconds(100)
    var failure: Error?
    var levelValue: Float = 0.7
    /// What stop returns: how long it recorded.
    var duration: TimeInterval = 1.5
    private(set) var isRecording = false
    private var url: URL?
    private var onAudio: (@Sendable ([Float]) -> Void)?
    /// Whether the last start asked for the audio as it arrives (the local model streams).
    private(set) var streamed = false
    /// How many times the mic was opened.
    private(set) var starts = 0

    func start(to url: URL, timeout: Duration, onAudio: (@Sendable ([Float]) -> Void)?) async throws {
        starts += 1
        // Like MicRecorder: the old recording goes before the mic opens.
        try? FileManager.default.removeItem(at: url)
        try? await Task.sleep(for: startDelay)
        if let failure { throw failure }
        self.url = url
        try? Data("fake audio".utf8).write(to: url)
        self.onAudio = onAudio
        streamed = onAudio != nil
        isRecording = true
    }

    /// Plays 16 kHz samples into the recording, as if spoken.
    func speak(_ samples: [Float]) {
        if isRecording { onAudio?(samples) }
    }

    func stop() async -> TimeInterval {
        isRecording = false
        onAudio = nil
        return duration
    }

    func cancel() async {
        isRecording = false
        onAudio = nil
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    func level() -> Float { isRecording ? levelValue : 0 }
}

/// A transcriber with no network. Answers `reply` after `delay` and keeps every call.
/// As the local model's server it answers `pieceReply` for each piece of a stream.
nonisolated final class FakeTranscriber: Transcribing, ChunkTranscribing, SampleTranscribing, @unchecked Sendable {
    var reply: Result<String, Error> = .success("Hello from the fake transcriber.")
    var delay: Duration = .milliseconds(100)
    private(set) var calls: [(file: URL, model: String, language: String?)] = []
    var isReady = true
    var pieceReply: Result<String, Error> = .success("Piece.")
    private(set) var pieces: [(seconds: Double, language: String?, prompt: String?)] = []

    func transcribe(wav: Data, language: String?, prompt: String?) async throws -> String {
        pieces.append((Double(wav.count - 44) / 2 / Double(WAV.rate), language, prompt))
        try? await Task.sleep(for: .milliseconds(20))
        return try pieceReply.get()
    }

    func resetPieces() { pieces = [] }

    var sampleReply: Result<String, Error> = .success("From memory.")
    private(set) var sampleCalls: [(count: Int, language: String?)] = []

    func transcribe(samples: [Float], model: String, language: String?) async throws -> String {
        sampleCalls.append((samples.count, language))
        try? await Task.sleep(for: .milliseconds(20))
        return try sampleReply.get()
    }

    func transcribe(_ file: URL, model: String, language: String?) async throws -> String {
        calls.append((file, model, language))
        try? await Task.sleep(for: delay)
        return try reply.get()
    }
}

/// A microphone that plays an audio file in real time, for measuring the
/// local model's streaming with clean speech: `APP_FAKE_MIC=<file>` with
/// `APP_STORE` (tools/latency.sh). The recording is the whole file.
nonisolated final class FileRecorder: AudioRecording, @unchecked Sendable {
    let source: URL
    private var player: Task<Void, Never>?
    private var started = ContinuousClock.now
    private let played = Mutex(0)

    init(source: URL) { self.source = source }

    func start(to url: URL, timeout: Duration, onAudio: (@Sendable ([Float]) -> Void)?) async throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: source, to: url)
        let samples = try Self.read(source)
        started = .now
        played.withLock { $0 = 0 }
        player = Task.detached {
            // 100 ms at a time, at the pace it was spoken.
            for start in stride(from: 0, to: samples.count, by: WAV.rate / 10) {
                if Task.isCancelled { return }
                let chunk = Array(samples[start ..< min(start + WAV.rate / 10, samples.count)])
                onAudio?(chunk)
                self.played.withLock { $0 += chunk.count }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stop() async -> TimeInterval {
        player?.cancel()
        await player?.value
        // What was played into onAudio, like the mic's samples written.
        return Double(played.withLock { $0 }) / Double(WAV.rate)
    }

    func cancel() async { player?.cancel() }

    func level() -> Float { 0.5 }

    /// 16 kHz mono floats, converted by AVAudioFile and AVAudioConverter.
    static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: file.processingFormat, to: MicRecorder.format) else { return [] }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / file.processingFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: MicRecorder.format, frameCapacity: capacity) else { return [] }
        nonisolated(unsafe) var given = false
        _ = converter.convert(to: output, error: nil) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// The voice command listener's microphone with no microphone: silent until
/// `play` speaks into it. The self-test, snapshots, and `APP_FAKE_MIC` copies
/// use it (`vtt voice hear <file>`).
nonisolated final class FakeVoiceMic: VoiceAudioSource, @unchecked Sendable {
    /// The self-test turns it on to check a denied microphone.
    var usesMicrophone = false
    var failure: Error?
    /// How many times it was opened.
    private(set) var opens = 0
    // A lock around a plain var: a closure read out of a Mutex thousands of times overflowed the stack.
    private let lock = NSLock()
    private var onAudio: (@Sendable ([Float]) -> Void)?

    var isOpen: Bool { lock.withLock { onAudio != nil } }

    func listen(onAudio: @escaping @Sendable ([Float]) -> Void) async throws {
        if let failure { throw failure }
        opens += 1
        lock.withLock { self.onAudio = onAudio }
    }

    func hush() async {
        lock.withLock { onAudio = nil }
    }

    /// Speaks 16 kHz samples into the open microphone, 100 ms at a time, then a
    /// second of quiet (the pause that ends an utterance). At the pace it was
    /// spoken, or at once. False when it was closed before the end.
    func play(_ samples: [Float], realTime: Bool = true) async -> Bool {
        let step = WAV.rate / 10
        let audio = samples + [Float](repeating: 0, count: WAV.rate)
        for start in stride(from: 0, to: audio.count, by: step) {
            guard let onAudio = lock.withLock({ self.onAudio }) else { return false }
            onAudio(Array(audio[start ..< min(start + step, audio.count)]))
            if realTime { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return true
    }

    /// Something said for `seconds`: a tone loud enough to be speech. The fake recognizer says what it was.
    static func speech(seconds: Double) -> [Float] {
        (0 ..< Int(seconds * Double(WAV.rate))).map { 0.3 * sin(Float($0) * 2 * .pi * 220 / Float(WAV.rate)) }
    }
}

/// A speech recognizer with no speech: answers `reply` for every clip.
nonisolated final class FakeRecognizer: PhraseRecognizing, @unchecked Sendable {
    var reply = ""
    var prepareFailure: Error?
    var prepareDelay: Duration = .zero
    private(set) var prepared: [[String]] = []
    /// The length of each clip it was asked about, in seconds.
    private(set) var clips: [Double] = []

    func locales(for language: String?) async -> [String] {
        VoiceLocales.pick(language: language, preferred: [], supported: ["en-US", "es-ES"])
    }

    func prepare(_ locales: [String]) async throws {
        try? await Task.sleep(for: prepareDelay)
        if let prepareFailure { throw prepareFailure }
        prepared.append(locales)
    }

    func transcribe(samples: [Float], locales: [String]) async throws -> [String] {
        clips.append(Double(samples.count) / Double(WAV.rate))
        return [reply]
    }
}
