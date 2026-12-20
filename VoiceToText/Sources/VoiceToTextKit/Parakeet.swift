import FluidAudio
import Foundation
import Synchronization

/// The two local models, both NVIDIA Parakeet on the Neural Engine through FluidAudio.
/// They download once from Hugging Face into FluidAudio's folder; no network after that.
/// - Ultra: TDT v3 post-trained as Parakeet Ultra (610 MB). 25 European languages,
///   detected from the speech; the language setting is only a script hint.
/// - Unified English: Parakeet Unified 0.6B, batch, int8 (600 MB). English only, with
///   punctuation; it ignores the language setting.
public enum Parakeet {
    /// The ids saved in settings.json and shown by `vtt`.
    public static let model = "parakeet-ultra-local"
    public static let unifiedEnglish = "parakeet-unified-en-local"
    public static let models = [model, unifiedEnglish]

    public enum Status: String, Sendable { case ready, noModel }

    public enum Variant: String, Sendable, CaseIterable {
        case ultra, unifiedEnglish

        public init?(model: String) {
            guard let variant = Self.allCases.first(where: { $0.model == model }) else { return nil }
            self = variant
        }

        public var model: String { self == .ultra ? Parakeet.model : Parakeet.unifiedEnglish }
        public var name: String { self == .ultra ? "Parakeet Ultra" : "Parakeet Unified English" }
        /// The first download, as Settings and the HUD say it.
        public var size: String { self == .ultra ? "610 MB" : "600 MB" }

        static let unifiedConfig = UnifiedConfig(family: .parakeetEnglish)

        public var directory: URL {
            switch self {
            case .ultra: AsrModels.defaultCacheDirectory(for: .ultra)
            case .unifiedEnglish:
                // Where UnifiedAsrManager.loadModels() downloads it.
                URL.applicationSupportDirectory.appending(path: "FluidAudio/Models", directoryHint: .isDirectory)
                    .appending(path: Self.unifiedConfig.family.repo.folderName, directoryHint: .isDirectory)
            }
        }

        /// Downloaded completely (an interrupted download is not ready).
        public var status: Status {
            switch self {
            case .ultra:
                return AsrModels.modelsExist(at: directory, version: .ultra) ? .ready : .noModel
            case .unifiedEnglish:
                let family = Self.unifiedConfig.family
                let files = [family.offlineEncoderFile(precision: .int8), family.decoderFile, family.jointDecisionFile, family.vocab]
                return files.allSatisfy { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) } ? .ready : .noModel
            }
        }
    }

    /// Ultra's language hint keeps its output in the language's script. Latin languages decode alike.
    static func hint(_ language: String?) -> Language? {
        language.flatMap(Language.init(rawValue:))
    }
}

/// Keeps the selected model loaded. Picking the other one replaces it; `unload` frees it.
/// A transcription with nothing loaded loads it first (the first time, downloads it).
public final class ParakeetTranscriber: Transcribing, SampleTranscribing, Sendable {
    public enum Engine: Sendable {
        case tdt(AsrManager)
        case unified(UnifiedAsrManager)
    }
    private typealias Variant = Parakeet.Variant
    private enum Phase {
        case off
        /// A download can't be stopped halfway: a pick, a switch away, and a pick again share one.
        case loading(Task<Engine, Error>, Variant)
        case ready(Engine, Variant)
        case failed(Variant, String)

        var variant: Variant? {
            switch self {
            case .off: nil
            case .loading(_, let variant), .ready(_, let variant), .failed(let variant, _): variant
            }
        }
    }
    private let state = Mutex(Phase.off)

    public init() {}

    /// The model in memory now, or nil.
    public var loadedModel: String? {
        state.withLock { if case .ready(_, let variant) = $0 { variant.model } else { nil } }
    }

    /// One model's: off when the other one (or nothing) is held.
    public func residency(of model: String) -> ModelResidency {
        state.withLock { phase in
            guard let variant = phase.variant, variant.model == model else { return .off }
            switch phase {
            case .off: return .off
            case .loading: return .loading
            case .ready: return .ready
            case .failed(_, let reason): return .failed(reason)
            }
        }
    }

    private static func makeEngine(_ variant: Variant) async throws -> Engine {
        switch variant {
        case .ultra:
            let models = try await AsrModels.downloadAndLoad(version: .ultra)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return .tdt(manager)
        case .unifiedEnglish:
            let manager = UnifiedAsrManager(config: Variant.unifiedConfig, encoderPrecision: .int8)
            try await manager.loadModels()
            return .unified(manager)
        }
    }

    /// Loads (and the first time downloads) the model. Safe to call again while it loads.
    @discardableResult
    public func load(_ model: String) async throws -> Engine {
        guard let variant = Variant(model: model) else { throw TranscriptionError.local("Parakeet: unknown model \(model)") }
        let task = state.withLock { phase -> Task<Engine, Error> in
            switch phase {
            case .ready(let engine, variant): return Task { engine }
            case .loading(let loading, variant): return loading
            default:
                let loading = Task { try await Self.makeEngine(variant) }
                phase = .loading(loading, variant)
                return loading
            }
        }
        do {
            let engine = try await task.value
            state.withLock { if case .loading(let current, _) = $0, current == task { $0 = .ready(engine, variant) } }
            return engine
        } catch {
            let message = "\(variant.name): \(error.localizedDescription)"
            state.withLock { if case .loading(let current, _) = $0, current == task { $0 = .failed(variant, message) } }
            throw TranscriptionError.local(message)
        }
    }

    /// Frees the model once no transcription holds it. A load still running finishes and is dropped.
    public func unload() {
        state.withLock { $0 = .off }
    }

    public func transcribe(_ file: URL, model: String, language: String?) async throws -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw TranscriptionError.emptyRecording }
        let engine = try await load(model)
        let samples: [Float]
        do {
            samples = try AudioConverter().resampleAudioFile(path: file.path)
        } catch {
            throw TranscriptionError.local("Parakeet could not read the recording: \(error.localizedDescription)")
        }
        return try await transcribe(samples, with: engine, language: language)
    }

    /// The recorder's own 16 kHz mono samples: no file to finish, read back, and resample at key-up.
    public func transcribe(samples: [Float], model: String, language: String?) async throws -> String {
        guard samples.count >= Self.audible else { return "" }
        return try await transcribe(samples, with: try await load(model), language: language)
    }

    /// Under a quarter second there is nothing to hear.
    static let audible = 4_000

    private func transcribe(_ samples: [Float], with engine: Engine, language: String?) async throws -> String {
        guard samples.count >= Self.audible else { return "" }
        // The models refuse less than 0.3 s, so a short word is padded with silence.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        let padded = samples + [Float](repeating: 0, count: max(0, minimum - samples.count))
        do {
            switch engine {
            case .tdt(let manager):
                var decoder = TdtDecoderState.make()
                return Transcript.clean(try await manager.transcribe(padded, decoderState: &decoder, language: Parakeet.hint(language)).text)
            case .unified(let manager):
                return Transcript.clean(try await manager.transcribe(padded))
            }
        } catch {
            throw TranscriptionError.local("Parakeet: \(error.localizedDescription)")
        }
    }
}

/// The samples of one dictation, as the recorder hands them over (from its queue).
/// Past `limit` (15 minutes: 58 MB) it lets go of them all: a long recording goes through the file.
public final class SampleBuffer: Sendable {
    private let state = Mutex((samples: [Float](), full: false))
    public let limit: Int

    public init(limit: Int = 15 * 60 * 16_000) {
        self.limit = limit
    }

    public func append(_ more: [Float]) {
        state.withLock { state in
            guard !state.full else { return }
            if state.samples.count + more.count > limit {
                state = ([], true)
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
