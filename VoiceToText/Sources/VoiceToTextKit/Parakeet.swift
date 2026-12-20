import FluidAudio
import Foundation
import Synchronization

/// Two Parakeet models on the Neural Engine through FluidAudio. No key, no
/// network after the first download (from Hugging Face, into FluidAudio's own folder).
/// - Ultra: NVIDIA Parakeet TDT v3 post-trained as Parakeet Ultra (610 MB). 25
///   European languages, detected from the speech: English said with Español
///   chosen stays English.
/// - Unified English: NVIDIA Parakeet Unified 0.6B, batch (full-attention 15 s
///   encoder, int8). English only, with punctuation and capitalization; the
///   language setting is ignored, and other languages come out as English words.
/// A 23 s dictation takes about 0.1 s on an M4 Pro, so nothing streams.
public enum Parakeet {
    /// The ids saved in settings.json and shown by `vtt`.
    public static let model = "parakeet-ultra-local"
    public static let unifiedEnglish = "parakeet-unified-en-local"
    public static let models = [model, unifiedEnglish]

    /// Ultra's (the default model): what the tools and the self-test wait for.
    public static var status: Status { Variant.ultra.status }

    public enum Status: String, Sendable {
        case ready, noModel
    }

    public enum Variant: String, Sendable, CaseIterable {
        case ultra, unifiedEnglish

        public init?(model: String) {
            switch model {
            case Parakeet.model: self = .ultra
            case Parakeet.unifiedEnglish: self = .unifiedEnglish
            default: return nil
            }
        }

        public var model: String {
            switch self {
            case .ultra: Parakeet.model
            case .unifiedEnglish: Parakeet.unifiedEnglish
            }
        }

        public var name: String {
            switch self {
            case .ultra: "Parakeet Ultra"
            case .unifiedEnglish: "Parakeet Unified English"
            }
        }

        /// The first download, as Settings and the HUD say it.
        public var size: String {
            switch self {
            case .ultra: "610 MB"
            case .unifiedEnglish: "\(Self.unifiedSize) MB"
            }
        }
        static let unifiedSize = 600

        static let ultraVersion = AsrModelVersion.ultra
        static let unifiedConfig = UnifiedConfig(family: .parakeetEnglish)
        static let unifiedPrecision = UnifiedEncoderPrecision.int8

        public var directory: URL {
            switch self {
            case .ultra: AsrModels.defaultCacheDirectory(for: Self.ultraVersion)
            case .unifiedEnglish:
                // Where UnifiedAsrManager.loadModels() downloads it.
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appending(path: "FluidAudio/Models", directoryHint: .isDirectory)
                    .appending(path: Self.unifiedConfig.family.repo.folderName, directoryHint: .isDirectory)
            }
        }

        /// Downloaded completely (an interrupted download is not ready).
        public var status: Status {
            switch self {
            case .ultra:
                return AsrModels.modelsExist(at: directory, version: Self.ultraVersion) ? .ready : .noModel
            case .unifiedEnglish:
                let family = Self.unifiedConfig.family
                let files = [family.offlineEncoderFile(precision: Self.unifiedPrecision), family.decoderFile,
                             family.jointDecisionFile, family.vocab]
                return files.allSatisfy { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) }
                    ? .ready : .noModel
            }
        }
    }

    /// The language hint keeps Ultra's output in the language's script. Latin
    /// languages decode alike, so it never translates.
    static func hint(_ language: String?) -> Language? {
        language.flatMap(Language.init(rawValue:))
    }
}

/// A model that takes a dictation's samples straight from the recorder.
public protocol SampleTranscribing: Sendable {
    func transcribe(samples: [Float], model: String, language: String?) async throws -> String
}

/// Keeps the selected Parakeet loaded (`load`), frees it when another model is
/// picked (`unload`). One variant is in memory at a time: picking the other one
/// replaces it. A transcription with nothing loaded loads it first: about 0.1 s
/// once downloaded, the download itself the first time.
public final class ParakeetTranscriber: Transcribing, SampleTranscribing, Sendable {
    /// A loaded model of either kind.
    public enum Engine: Sendable {
        case tdt(AsrManager)
        case unified(UnifiedAsrManager)
    }
    private typealias Variant = Parakeet.Variant
    private enum Phase {
        case off
        /// Runs to the end once started (a download can't be stopped halfway), so a
        /// pick, a switch away, and a pick again share one download. `kept`: this
        /// variant is selected; a load that finishes when it is not keeps nothing.
        case loading(Task<Engine, Error>, Variant, kept: Bool)
        case ready(Engine, Variant)
        case failed(Variant, String)

        var variant: Variant? {
            switch self {
            case .off: nil
            case .loading(_, let variant, _), .ready(_, let variant), .failed(let variant, _): variant
            }
        }
        /// Selected: a transcription for the other variant must not replace it.
        var isKept: Bool {
            switch self {
            case .loading(_, _, let kept): kept
            case .ready: true
            case .off, .failed: false
            }
        }
    }
    private let state = Mutex(Phase.off)

    public init() {}

    public var isLoaded: Bool { residency == .ready }
    public var isLoading: Bool { residency == .loading }
    /// The model in memory now, or nil.
    public var loadedModel: String? {
        state.withLock { phase in
            if case .ready(_, let variant) = phase { variant.model } else { nil }
        }
    }

    /// Whichever variant is in memory, loading, or failed.
    public var residency: ModelResidency {
        state.withLock { phase in
            switch phase {
            case .off: .off
            case .loading: .loading
            case .ready: .ready
            case .failed(_, let reason): .failed(reason)
            }
        }
    }

    /// One model's: off when the other variant (or nothing) is the one held.
    public func residency(of model: String) -> ModelResidency {
        guard let variant = Variant(model: model) else { return .off }
        return state.withLock { $0.variant == variant } ? residency : .off
    }

    private static func makeEngine(_ variant: Variant) async throws -> Engine {
        switch variant {
        case .ultra:
            let models = try await AsrModels.downloadAndLoad(version: Variant.ultraVersion)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return .tdt(manager)
        case .unifiedEnglish:
            let manager = UnifiedAsrManager(config: Variant.unifiedConfig, encoderPrecision: Variant.unifiedPrecision)
            try await manager.loadModels()
            return .unified(manager)
        }
    }

    /// Loads (and the first time downloads) the model. Safe to call again while it loads.
    /// `keep` is for picking the model; a transcription joins the load without keeping
    /// it, so one that ends after the person switched away does not hold 600 MB.
    @discardableResult
    public func load(_ model: String = Parakeet.model, keep: Bool = true) async throws -> Engine {
        guard let variant = Variant(model: model) else {
            throw TranscriptionError.local("Parakeet: unknown model \(model)")
        }
        let task = state.withLock { phase -> Task<Engine, Error> in
            switch phase {
            case .ready(let engine, variant):
                return Task { engine }
            case .loading(let loading, variant, let kept):
                phase = .loading(loading, variant, kept: kept || keep)
                return loading
            case _ where !keep && phase.isKept:
                // The other variant is selected: this one loads for this transcription only.
                return Task { try await Self.makeEngine(variant) }
            default:
                let loading = Task { try await Self.makeEngine(variant) }
                // The same one failed while selected: loading it again for a dictation keeps it.
                let failedHere = if case .failed(variant, _) = phase { true } else { false }
                phase = .loading(loading, variant, kept: keep || failedHere)
                return loading
            }
        }
        do {
            let engine = try await task.value
            state.withLock { phase in
                if case .loading(let current, _, let kept) = phase, current == task { phase = kept ? .ready(engine, variant) : .off }
            }
            return engine
        } catch {
            let message = "\(variant.name): \(error.localizedDescription)"
            state.withLock { phase in
                if case .loading(let current, _, let kept) = phase, current == task { phase = kept ? .failed(variant, message) : .off }
            }
            throw TranscriptionError.local(message)
        }
    }

    /// Frees the model's memory once no transcription holds it (it is not
    /// cleaned up under a running one). A load still running finishes but is dropped.
    public func unload() {
        state.withLock { phase in
            // A load still running finishes, shared by a pick again, but keeps nothing.
            if case .loading(let loading, let variant, _) = phase { phase = .loading(loading, variant, kept: false) } else { phase = .off }
        }
    }

    public func transcribe(_ file: URL, model: String, language: String?) async throws -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw TranscriptionError.emptyRecording }
        let engine = try await load(model, keep: false)
        let samples: [Float]
        do {
            samples = try AudioConverter().resampleAudioFile(path: file.path)
        } catch {
            throw TranscriptionError.local("Parakeet could not read the recording: \(error.localizedDescription)")
        }
        return try await transcribe(samples, with: engine, language: language)
    }

    /// The recorder's own 16 kHz mono samples, kept in memory while the person
    /// talks: no file to finish, read back, and resample at key-up.
    public func transcribe(samples: [Float], model: String, language: String?) async throws -> String {
        guard samples.count >= Self.audible else { return "" }
        return try await transcribe(samples, with: try await load(model, keep: false), language: language)
    }

    /// Under a quarter second there is nothing to hear.
    static let audible = 4_000

    private func transcribe(_ samples: [Float], with engine: Engine, language: String?) async throws -> String {
        guard samples.count >= Self.audible else { return "" }
        // The models refuse less than their minimum (0.3 s), so a short word is padded with silence.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        let padded = samples + [Float](repeating: 0, count: max(0, minimum - samples.count))
        do {
            switch engine {
            case .tdt(let manager):
                var decoder = TdtDecoderState.make()
                let result = try await manager.transcribe(padded, decoderState: &decoder, language: Parakeet.hint(language))
                return Transcript.clean(result.text)
            case .unified(let manager):
                // English only: no language hint.
                return Transcript.clean(try await manager.transcribe(padded))
            }
        } catch {
            throw TranscriptionError.local("Parakeet: \(error.localizedDescription)")
        }
    }
}

/// The samples of one dictation, as the recorder hands them over (from its
/// queue), for a model that takes them whole at key-up.
/// Past `limit` (15 minutes: 58 MB) it lets go of them all and stays empty:
/// a long recording goes through the file instead of holding hundreds of MB.
public final class SampleBuffer: Sendable {
    private struct State {
        var samples: [Float] = []
        var full = false
    }
    private let state = Mutex(State())
    public let limit: Int

    public init(limit: Int = 15 * 60 * WAV.rate) {
        self.limit = limit
    }

    /// Safe from the recorder's queue.
    public func append(_ more: [Float]) {
        state.withLock { state in
            guard !state.full else { return }
            if state.samples.count + more.count > limit {
                state.full = true
                state.samples = []
            } else {
                state.samples += more
            }
        }
    }

    /// Everything so far, emptied. Empty once the limit was passed.
    public func take() -> [Float] {
        state.withLock { state in
            defer { state.samples = [] }
            return state.samples
        }
    }
}
