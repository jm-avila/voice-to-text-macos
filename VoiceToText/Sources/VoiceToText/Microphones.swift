import CoreAudio
import Foundation
import Observation
import Synchronization

/// An input device, as Settings and `vtt status` show it.
nonisolated struct Microphone: Equatable, Sendable {
    /// Core Audio's UID: stays the same across reboots and replugs. Saved as `microphone` in settings.json.
    var uid: String
    var name: String
    /// AirPods and other Bluetooth headsets: about 3 s to open (the headset switches to call mode),
    /// and while open the headset plays at call quality.
    var isBluetooth: Bool
}

/// The Mac's microphones, kept up to date as they come and go, and the one macOS uses by default.
@Observable
final class Microphones {
    private(set) var all: [Microphone] = []
    private(set) var systemDefault: Microphone?
    /// A device came or went, or the default changed.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var listening = false

    init() { refresh() }

    /// Starts following changes (the live app; the self-test and snapshots stay put).
    func follow() {
        guard !listening else { return }
        listening = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.onChange()
                }
            }
        }
    }

    func refresh() {
        let found = Self.inputs()
        if found != all { all = found }
        let current = Self.defaultInput().flatMap(Self.microphone)
        if current != systemDefault { systemDefault = current }
    }

    /// Snapshots only: devices this Mac may not have (AirPods). `refresh()` puts the real ones back.
    func stand(in all: [Microphone], systemDefault: Microphone?) {
        self.all = all
        self.systemDefault = systemDefault
    }

    /// What a dictation records from with this choice: the chosen one if it is plugged in, else the default.
    func using(_ uid: String) -> Microphone? {
        all.first { $0.uid == uid && !uid.isEmpty } ?? systemDefault
    }

    /// The name for a saved choice, for Settings: "" is the system's.
    func name(_ uid: String) -> String? {
        all.first { $0.uid == uid }?.name
    }

    // MARK: Core Audio

    /// The device to open for this choice, or nil to leave the engine on the system default.
    nonisolated static func deviceID(uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        return devices().first { string($0, kAudioDevicePropertyDeviceUID) == uid && hasInput($0) }
    }

    nonisolated static func inputs() -> [Microphone] {
        devices().filter(hasInput).compactMap(microphone).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated private static func microphone(_ id: AudioDeviceID) -> Microphone? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let name = string(id, kAudioObjectPropertyName) ?? uid
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport)
        let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        return Microphone(uid: uid, name: name, isBluetooth: bluetooth)
    }

    nonisolated private static func defaultInput() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    nonisolated private static func devices() -> [AudioDeviceID] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// Has at least one input channel: a microphone, not only speakers.
    nonisolated private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return false }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    nonisolated private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    nonisolated private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}

/// The saved choice, readable from the recorders' queues: they read it each time the mic opens.
nonisolated final class MicrophoneChoice: Sendable {
    private let value = Mutex("")

    var uid: String {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}
