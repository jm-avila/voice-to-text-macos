@preconcurrency import AVFoundation
import Synchronization
import VoiceToTextKit

/// Records the microphone to a file. MicRecorder is the real one; the
/// self-test and snapshots use FakeRecorder (Fakes.swift).
nonisolated protocol AudioRecording: AnyObject, Sendable {
    /// Opens the mic and returns once audio is arriving, so the person knows
    /// when to talk. Throws when the mic fails or stays silent for `timeout`.
    /// `onAudio` gets the audio as it arrives, 16 kHz mono, in order.
    func start(to url: URL, timeout: Duration, onAudio: (@Sendable ([Float]) -> Void)?) async throws
    /// Stops and closes the file. Returns its length in seconds.
    func stop() async -> TimeInterval
    /// Stops and deletes the file.
    func cancel() async
    /// The input level right now, 0 to 1, for the meter.
    func level() -> Float
}

nonisolated enum RecorderError: LocalizedError {
    case microphoneOff
    case couldNotStart
    case silent(Duration)

    var errorDescription: String? {
        switch self {
        case .microphoneOff: "Microphone access is off. Turn on VoiceToText in System Settings › Privacy & Security › Microphone"
        case .couldNotStart: "The microphone could not start"
        case .silent(let timeout): "The microphone sent no audio within \(timeout.components.seconds) s"
        }
    }
}

/// AVAudioEngine: the mic's audio, resampled to 16 kHz mono, goes to an
/// AAC file (48 kbps, about 6 KB a second, the bash tool's format) and, while
/// the local model streams, to `onAudio`. The tap only copies samples; the
/// rest runs on one serial queue, which owns every piece of state here:
/// opening a cold mic can block for seconds, and the main thread must keep
/// drawing the HUD meanwhile.
nonisolated final class MicRecorder: AudioRecording, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.jmavila.voicetotext.mic")
    private var engine: AVAudioEngine?
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var onAudio: (@Sendable ([Float]) -> Void)?
    /// Samples written, at 16 kHz.
    private var written: AVAudioFramePosition = 0
    /// The float's bits: the meter reads it from the main thread without waiting
    /// for the queue, which can be busy opening a new mic for seconds.
    private let lastLevel = Atomic<UInt32>(0)
    private var configurationObserver: NSObjectProtocol?
    /// The chosen microphone's UID ("" for the system's), read each time the mic opens.
    private let device: @Sendable () -> String

    init(device: @escaping @Sendable () -> String = { "" }) {
        self.device = device
    }

    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    nonisolated(unsafe) static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 48_000,
    ]

    func start(to url: URL, timeout: Duration, onAudio: (@Sendable ([Float]) -> Void)?) async throws {
        // Asks the first time; answers at once after that.
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.microphoneOff }
        try await open(file: url, onAudio: onAudio)
        // Live once the first samples are written. A cold mic can take seconds;
        // speech before this moment would be lost.
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if queue.sync(execute: { written > 0 }) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await cancel()
        throw RecorderError.silent(timeout)
    }

    /// Opens the mic. With no file the audio only goes to `onAudio` (the voice command listener).
    private func open(file url: URL?, onAudio: (@Sendable ([Float]) -> Void)?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if let url {
                        try? FileManager.default.removeItem(at: url)
                        self.file = try AVAudioFile(forWriting: url, settings: Self.settings,
                                                    commonFormat: .pcmFormatFloat32, interleaved: false)
                    }
                    self.onAudio = onAudio
                    self.written = 0
                    try self.startEngine()
                    continuation.resume()
                } catch {
                    self.close()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// On the queue: a new engine on the chosen microphone (the system's when none is chosen or
    /// it is unplugged), its tap, and a watch for device changes.
    private func startEngine() throws {
        let engine = AVAudioEngine()
        self.engine = engine
        // A headset plugged in or out stops the engine: listen to the new mic. Watched before it
        // starts, so an engine that fails to start mid-switch still hears the switch finish.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            // Removed in close(), so holding the recorder here is not a cycle.
            self.queue.async { self.restart() }
        }
        // Before the input's format is read: the format is the device's.
        if var id = Microphones.deviceID(uid: device()), let unit = engine.inputNode.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        try listen(engine)
    }

    /// On the queue: a tap in the mic's own format, and a converter from it to 16 kHz mono.
    private func listen(_ engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: Self.format) else { throw RecorderError.couldNotStart }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 1_600, format: format) { [weak self] buffer, _ in
            // The audio thread: copy the first channel and leave.
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            queue.async { self.write(samples, format: mono) }
        }
        engine.prepare()
        try engine.start()
    }

    /// On the queue: a fresh engine, so a chosen mic that was unplugged falls back to the system's
    /// and one plugged back in is picked up. The file and `onAudio` carry on.
    private func restart() {
        guard let engine else { return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // A mic still switching (AirPods going to call mode) may not start yet: try again in a moment,
        // until it does or the recording closes. The file keeps what was said.
        if (try? startEngine()) == nil, let failed = self.engine {
            failed.inputNode.removeTap(onBus: 0)
            failed.stop()
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                if self?.engine === failed { self?.restart() }
            }
        }
    }

    /// On the queue: resample, append to the file, hand to the stream, measure the level.
    private func write(_ samples: [Float], format: AVAudioFormat) {
        guard engine != nil, let converter, converter.inputFormat == format, !samples.isEmpty,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let capacity = AVAudioFrameCount(Double(samples.count) * Self.format.sampleRate / format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var given = false
        let status = converter.convert(to: output, error: nil) { _, inputStatus in
            if given { inputStatus.pointee = .noDataNow; return nil }
            given = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, output.frameLength > 0 else { return }
        try? file?.write(from: output)
        written += AVAudioFramePosition(output.frameLength)
        let converted = Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
        onAudio?(converted)
        let power = converted.reduce(Float(0)) { $0 + $1 * $1 } / Float(converted.count)
        lastLevel.store(Meter.level(decibels: power > 0 ? 10 * log10(power) : -160).bitPattern, ordering: .relaxed)
    }

    /// On the queue: no more audio. Dropping the file finishes it on disk.
    private func close() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        file = nil
        converter = nil
        onAudio = nil
        lastLevel.store(0, ordering: .relaxed)
    }

    func stop() async -> TimeInterval {
        await withCheckedContinuation { continuation in
            queue.async {
                // No tap runs after removeTap returns, but its last samples are
                // queued behind this block: close after them, from the back of the queue.
                self.engine?.inputNode.removeTap(onBus: 0)
                self.engine?.stop()
                self.queue.async {
                    let seconds = Double(self.written) / Self.format.sampleRate
                    self.close()
                    continuation.resume(returning: seconds)
                }
            }
        }
    }

    func cancel() async {
        await withCheckedContinuation { continuation in
            queue.async {
                let url = self.file?.url
                self.close()
                if let url { try? FileManager.default.removeItem(at: url) }
                continuation.resume()
            }
        }
    }

    func level() -> Float {
        Float(bitPattern: lastLevel.load(ordering: .relaxed))
    }
}

/// The voice command listener's microphone while no dictation runs: the same
/// engine and resampling, with no file. Its own instance, closed before the
/// dictation's recorder opens, so two engines never hold the mic at once.
extension MicRecorder: VoiceAudioSource {
    var usesMicrophone: Bool { true }

    func listen(onAudio: @escaping @Sendable ([Float]) -> Void) async throws {
        // Never asks: turning voice commands on does (VoiceControl).
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw RecorderError.microphoneOff }
        try await open(file: nil, onAudio: onAudio)
    }

    func hush() async { await cancel() }
}
