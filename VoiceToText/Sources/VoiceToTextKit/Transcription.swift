import Foundation

/// Turns an audio file into text: Parakeet in the app, a fake in the self-test.
public protocol Transcribing: Sendable {
    func transcribe(_ file: URL, model: String, language: String?) async throws -> String
}

/// Takes a dictation's 16 kHz samples straight from the recorder.
public protocol SampleTranscribing: Sendable {
    func transcribe(samples: [Float], model: String, language: String?) async throws -> String
}

/// Why a transcription failed, in words the person can act on.
public enum TranscriptionError: LocalizedError, Equatable {
    case emptyRecording
    case local(String)

    public var errorDescription: String? {
        switch self {
        case .emptyRecording: "The recording is empty"
        case .local(let message): message
        }
    }
}
