@preconcurrency import AVFoundation
import Foundation
import Speech

/// Turns a short clip into words, for the voice command listener. Not the
/// dictation model: it only has to hear "start dictation".
public protocol PhraseRecognizing: Sendable {
    /// The locales to listen in, for a dictation language ("es", or nil to detect).
    func locales(for language: String?) async -> [String]
    /// Gets what the locales need (the first time, a download). Throws when it can't.
    func prepare(_ locales: [String]) async throws
    /// What was said, as heard in each locale. 16 kHz mono samples.
    func transcribe(samples: [Float], locales: [String]) async throws -> [String]
}

public enum PhraseRecognizerError: LocalizedError {
    case noLocale
    case badAudio

    public var errorDescription: String? {
        switch self {
        case .noLocale: "This Mac has no on-device speech recognition for your language"
        case .badAudio: "The speech recognizer could not read the audio"
        }
    }
}

/// Apple's on-device speech (SpeechAnalyzer with SpeechTranscriber, macOS 26).
/// It runs on this Mac, needs no key and no Speech Recognition permission, and
/// takes about 0.1 s for a two-second clip. Each locale's model is a system
/// asset, downloaded once by `prepare`. A new analyzer per clip: no session to
/// keep alive or restart, and nothing running between utterances.
public struct AppleSpeechRecognizer: PhraseRecognizing {
    public init() {}

    public func locales(for language: String?) async -> [String] {
        let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        return VoiceLocales.pick(language: language, preferred: Locale.preferredLanguages, supported: supported)
    }

    public func prepare(_ locales: [String]) async throws {
        guard !locales.isEmpty else { throw PhraseRecognizerError.noLocale }
        let modules = locales.map(Self.transcriber)
        // nil: everything is installed already.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    public func transcribe(samples: [Float], locales: [String]) async throws -> [String] {
        var heard: [String] = []
        for locale in locales {
            heard.append(try await Self.transcribe(samples, locale: locale))
        }
        return heard
    }

    private static func transcriber(_ locale: String) -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: locale), transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
    }

    private static func transcribe(_ samples: [Float], locale: String) async throws -> String {
        let transcriber = transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let buffer = buffer(samples, as: format) else { throw PhraseRecognizerError.badAudio }
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        feed.yield(AnalyzerInput(buffer: buffer))
        feed.finish()
        let reading = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        do {
            if let end = try await analyzer.analyzeSequence(input) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            reading.cancel()
            throw error
        }
        return Transcript.clean(try await reading.value)
    }

    /// The samples in the format the analyzer asks for (16 kHz, 16-bit on macOS 26).
    private static func buffer(_ samples: [Float], as format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(WAV.rate), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        if source == format { return input }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / source.sampleRate) + 1024
        guard let converter = AVAudioConverter(from: source, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var given = false
        let status = converter.convert(to: output, error: nil) { _, state in
            if given { state.pointee = .endOfStream; return nil }
            given = true
            state.pointee = .haveData
            return input
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}
