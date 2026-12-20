import Foundation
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

/// A transcriber with no model. Answers `reply` for a file after `delay`, `sampleReply` for
/// samples from memory, and keeps every call.
nonisolated final class FakeTranscriber: Transcribing, SampleTranscribing, @unchecked Sendable {
    var reply: Result<String, Error> = .success("Hello from the fake transcriber.")
    var delay: Duration = .milliseconds(100)
    private(set) var calls: [(file: URL, model: String, language: String?)] = []
    var sampleReply: Result<String, Error> = .success("From memory.")
    private(set) var sampleCalls: [(count: Int, model: String, language: String?)] = []

    func transcribe(samples: [Float], model: String, language: String?) async throws -> String {
        sampleCalls.append((samples.count, model, language))
        try? await Task.sleep(for: .milliseconds(20))
        return try sampleReply.get()
    }

    func transcribe(_ file: URL, model: String, language: String?) async throws -> String {
        calls.append((file, model, language))
        try? await Task.sleep(for: delay)
        return try reply.get()
    }
}
