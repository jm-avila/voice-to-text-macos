import AVFoundation
import Observation
import Synchronization
import VoiceToTextKit

/// Where the voice command listener's audio comes from while no dictation
/// runs. MicRecorder is the real one (Recorder.swift); FakeVoiceMic plays files.
nonisolated protocol VoiceAudioSource: AnyObject, Sendable {
    /// False for the fake: no microphone permission to wait for.
    var usesMicrophone: Bool { get }
    /// Opens it. `onAudio` gets 16 kHz mono samples, in order, until `hush`.
    func listen(onAudio: @escaping @Sendable ([Float]) -> Void) async throws
    /// Closes it: the microphone is free when this returns.
    func hush() async
}

/// Takes the audio (from the idle microphone, or from the dictation's recorder
/// while one runs) on whatever thread it arrives, and hands over each utterance.
nonisolated final class VoiceEar: Sendable {
    enum Mode: Sendable {
        /// Not listening: audio is dropped.
        case off
        /// Idle: an utterance must be a command and nothing else.
        case whole
        /// A dictation is being recorded: it ends with the stop or cancel phrase.
        case tail
    }

    struct Heard: Sendable {
        var utterance: Utterance
        var mode: Mode
        /// Which turn of the microphone it came from: an older one is stale.
        var turn: Int
    }

    private struct State {
        var mode = Mode.off
        var turn = 0
        var detector = UtteranceDetector()
    }
    private let state = Mutex(State())
    let utterances: AsyncStream<Heard>
    private let output: AsyncStream<Heard>.Continuation

    init() {
        (utterances, output) = AsyncStream.makeStream(of: Heard.self, bufferingPolicy: .bufferingNewest(4))
    }

    /// Safe from the audio queue.
    func append(_ samples: [Float]) {
        let heard = state.withLock { state -> [Heard] in
            guard state.mode != .off else { return [] }
            // Idle, only a short utterance can be a command: longer ones are never recognized.
            return state.detector.append(samples)
                .filter { state.mode == .tail || $0.isWhole }
                .map { Heard(utterance: $0, mode: state.mode, turn: state.turn) }
        }
        heard.forEach { output.yield($0) }
    }

    /// A new turn: what was heard before it is forgotten.
    func set(_ mode: Mode) {
        state.withLock { state in
            state.mode = mode
            state.turn += 1
            state.detector.reset()
        }
    }

    var mode: Mode { state.withLock { $0.mode } }
    var turn: Int { state.withLock { $0.turn } }
}

/// The dictation's recorder, with the voice command listener beside it: the
/// listener lets go of the microphone before the recorder opens it, hears the
/// recorder's own audio while it records (for the stop phrase), and takes the
/// microphone back when it closes. One engine holds the mic at a time.
nonisolated final class ListeningRecorder: AudioRecording, @unchecked Sendable {
    let inner: AudioRecording
    private let ear: VoiceEar
    private let openings = Atomic<Int>(0)
    /// Set once by Services, before anything records. True when the listener wants the audio.
    var willOpen: (@Sendable (_ opening: Int) async -> Bool)?
    var didClose: (@Sendable (_ opening: Int) -> Void)?

    init(_ inner: AudioRecording, ear: VoiceEar) {
        self.inner = inner
        self.ear = ear
    }

    func start(to url: URL, timeout: Duration, onAudio: (@Sendable ([Float]) -> Void)?) async throws {
        let opening = openings.add(1, ordering: .sequentiallyConsistent).newValue
        let listening = await willOpen?(opening) ?? false
        do {
            try await inner.start(to: url, timeout: timeout, onAudio: listening ? Self.both(onAudio, ear) : onAudio)
        } catch {
            didClose?(opening)
            throw error
        }
    }

    func stop() async -> TimeInterval {
        let seconds = await inner.stop()
        // Not waited for: the text must not wait for the idle microphone to open again.
        didClose?(openings.load(ordering: .sequentiallyConsistent))
        return seconds
    }

    func cancel() async {
        await inner.cancel()
        didClose?(openings.load(ordering: .sequentiallyConsistent))
    }

    func level() -> Float { inner.level() }

    private static func both(_ onAudio: (@Sendable ([Float]) -> Void)?, _ ear: VoiceEar) -> @Sendable ([Float]) -> Void {
        { samples in
            onAudio?(samples)
            ear.append(samples)
        }
    }
}

extension AudioRecording {
    /// The recorder itself, without the listener around it (the self-test's fake).
    nonisolated var base: AudioRecording { (self as? ListeningRecorder)?.inner ?? self }
}

/// Voice command mode: while it is on, a spoken phrase starts a dictation, and
/// another one stops or cancels it. Off by default (Settings › Voice Commands).
///
/// Idle, it holds the microphone and checks each short utterance; while a
/// dictation records, it hears the recorder's audio. Either way the words come
/// from Apple's on-device speech, and the command goes to `Dictation.hear`,
/// which checks the same table as the shortcut.
@Observable
final class VoiceControl {
    enum Status: Equatable {
        case off
        /// The microphone is not allowed: nothing is heard.
        case needsMicrophone
        /// Getting the system's speech model for the language (once).
        case preparing
        case failed(String)
        case listening

        var name: String {
            switch self {
            case .off: "off"
            case .needsMicrophone: "needsMicrophone"
            case .preparing: "preparing"
            case .failed: "failed"
            case .listening: "listening"
            }
        }
    }

    /// The last command heard, and whether it did anything.
    struct Command: Equatable {
        var command: VoiceCommand
        var phrase: String
        var text: String
        var acted: Bool
        var date: Date
    }

    private(set) var status = Status.off
    private(set) var lastCommand: Command?
    /// The speech locales in use ("es-ES", "en-US").
    private(set) var locales: [String] = []
    /// What the last utterance was heard as, in each locale, command or not (memory only, for `vtt status`).
    private(set) var lastHeard: [String] = []
    /// Utterances checked for a command since the app started.
    private(set) var checked = 0
    /// Settings shows the phrases' fields (closed until asked for: the window stays short).
    var showsPhrases = false

    @ObservationIgnored private let dictation: Dictation
    @ObservationIgnored private let permissions: Permissions
    @ObservationIgnored let ear: VoiceEar
    @ObservationIgnored let source: VoiceAudioSource
    @ObservationIgnored let recognizer: PhraseRecognizing
    /// The status changed: the menu redraws.
    @ObservationIgnored var onChange: () -> Void = {}

    /// One change at a time: opening and closing the microphone never overlap.
    @ObservationIgnored private var queue = Task<Void, Never> {}
    @ObservationIgnored private var idleOpen = false
    @ObservationIgnored private var recorderOpen = false
    @ObservationIgnored private var latestOpening = 0
    /// The locales whose speech model is ready, being fetched, or failed (and why).
    @ObservationIgnored private var prepared: [String]?
    @ObservationIgnored private var preparing: [String]?
    @ObservationIgnored private var failed: (locales: [String], reason: String)?
    @ObservationIgnored private var retry: Task<Void, Never>?

    static let retryAfter: Duration = .seconds(5)

    init(dictation: Dictation, permissions: Permissions, ear: VoiceEar, source: VoiceAudioSource, recognizer: PhraseRecognizing) {
        self.dictation = dictation
        self.permissions = permissions
        self.ear = ear
        self.source = source
        self.recognizer = recognizer
        Task { [weak self, utterances = ear.utterances] in
            for await heard in utterances { await self?.check(heard) }
        }
    }

    var isEnabled: Bool { dictation.settings.voiceCommands }
    var isListening: Bool { status == .listening }

    /// After the setting, the phrases, the language, or the microphone's permission changed.
    @discardableResult
    func sync() -> Task<Void, Never> {
        // What it says changes at once; the microphone follows on the queue, a moment later.
        if !isEnabled {
            ear.set(.off)
            set(.off)
        } else if status == .off, dictation.settings.voicePhrases.problem == nil {
            set(.preparing)
        }
        return enqueue { await self.apply() }
    }

    /// Another microphone: the idle one closes and opens again on it. A dictation's recorder reads the
    /// choice when it opens, so one that is recording keeps its mic.
    func reopen() {
        enqueue {
            guard self.idleOpen else { return }
            await self.closeIdle()
            await self.apply()
        }
    }

    /// Loads the speech model again after it failed (Settings' Try Again).
    func tryAgain() {
        failed = nil
        sync()
    }

    // MARK: The microphone changes hands

    /// The dictation's recorder is about to open the mic: let go of it first.
    /// True when the recorder's audio should come here too.
    func recorderWillOpen(_ opening: Int) async -> Bool {
        latestOpening = opening
        await enqueue {
            self.recorderOpen = true
            await self.closeIdle()
            self.ear.set(self.isReady ? .tail : .off)
        }.value
        // Wired whenever the mode is on, ready or not: the ear drops audio while off and hears
        // the stop phrase once the speech model is ready mid-dictation. Off, the recorder is untouched.
        return isEnabled
    }

    /// The recorder closed (stopped, canceled, or failed to open): listen idle again.
    func recorderDidClose(_ opening: Int) {
        // A close that arrives after the next opening is not that one's.
        guard opening == latestOpening else { return }
        enqueue {
            guard opening == self.latestOpening else { return }
            self.recorderOpen = false
            await self.apply()
        }
    }

    // MARK: Hearing

    /// An utterance from the ear: recognized on this Mac, then checked for a command.
    private func check(_ heard: VoiceEar.Heard) async {
        guard ear.turn == heard.turn, isReady else { return }
        let texts = (try? await recognizer.transcribe(samples: heard.utterance.samples, locales: locales)) ?? []
        // The microphone changed hands while it was recognized: it belongs to an older turn.
        guard ear.turn == heard.turn else { return }
        checked += 1
        lastHeard = texts
        await act(on: texts, whole: heard.mode == .whole)
    }

    /// Recognized text, as if just heard (`vtt voice say`, and the self-test).
    @discardableResult
    func hear(_ text: String) async -> Command? {
        guard isReady else { return nil }
        checked += 1
        return await act(on: [text], whole: dictation.phaseName != "recording")
    }

    @discardableResult
    private func act(on texts: [String], whole: Bool) async -> Command? {
        let phrases = dictation.settings.voicePhrases
        guard let (text, match) = texts.lazy.compactMap({ text in
            VoiceMatcher.command(in: text, whole: whole, phrases: phrases).map { (text, $0) }
        }).first else { return nil }
        var command = Command(command: match.command, phrase: match.phrase, text: text, acted: false, date: .now)
        lastCommand = command
        command.acted = await dictation.hear(match.command)
        lastCommand = command
        return command
    }

    // MARK: State

    /// On, with phrases that can be used and the speech model in place.
    private var isReady: Bool {
        isEnabled && dictation.settings.voicePhrases.problem == nil && prepared != nil && prepared == locales
    }

    private func apply() async {
        retry?.cancel()
        let settings = dictation.settings
        guard settings.voiceCommands, settings.voicePhrases.problem == nil else {
            // Turning it on again tries a failed speech model once more.
            failed = nil
            await stop(.off)
            return
        }
        let wanted = await recognizer.locales(for: settings.languageCode)
        if locales != wanted { locales = wanted }
        guard prepared == wanted else {
            if let failed, failed.locales == wanted {
                await stop(.failed(failed.reason))
            } else {
                if preparing != wanted { prepare(wanted) }
                await stop(.preparing)
            }
            return
        }
        // While a dictation records, the audio comes through its recorder.
        if recorderOpen {
            if ear.mode != .tail { ear.set(.tail) }
            set(.listening)
            return
        }
        if source.usesMicrophone {
            // Turning voice commands on is what asks.
            if permissions.microphone == .notAsked {
                // While macOS asks, it says what it waits for.
                set(.needsMicrophone)
                _ = await permissions.requestMicrophone()
            }
            guard permissions.microphone == .granted else {
                await stop(.needsMicrophone)
                return
            }
        }
        if !idleOpen {
            do {
                try await source.listen(onAudio: ear.append)
                idleOpen = true
            } catch {
                await stop(.failed(error.localizedDescription))
                // No microphone plugged in, or another app holds it: try again while it is wanted.
                retry = Task { [weak self] in
                    try? await Task.sleep(for: Self.retryAfter)
                    guard !Task.isCancelled else { return }
                    self?.sync()
                }
                return
            }
        }
        if ear.mode != .whole { ear.set(.whole) }
        set(.listening)
    }

    /// Fetches the speech model off the queue: a download must not hold up a dictation.
    private func prepare(_ wanted: [String]) {
        preparing = wanted
        Task {
            do {
                try await recognizer.prepare(wanted)
                prepared = wanted
            } catch {
                failed = (wanted, "Speech model: \(error.localizedDescription)")
            }
            if preparing == wanted { preparing = nil }
            sync()
        }
    }

    /// Not listening, and why: the microphone is released before this returns.
    private func stop(_ status: Status) async {
        ear.set(.off)
        await closeIdle()
        set(status)
    }

    private func closeIdle() async {
        guard idleOpen else { return }
        await source.hush()
        idleOpen = false
    }

    private func set(_ new: Status) {
        guard new != status else { return }
        status = new
        onChange()
    }

    @discardableResult
    private func enqueue(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let previous = queue
        let task = Task {
            await previous.value
            await work()
        }
        queue = task
        return task
    }
}
