import AppKit
import VoiceToTextKit

// VoiceToText: push-to-talk dictation in the menu bar, with Parakeet on this Mac.
//   VoiceToText                       the app (menu bar only, no Dock icon)
//   APP_STORE=<folder> VoiceToText    use another folder for history and settings (tests, experiments)
//   APP_SNAPSHOT=<dir> VoiceToText    save PNGs of the HUD states and Settings in light and dark, then quit
//   APP_SEED=1 VoiceToText            fill an empty /tmp store with sample history (tools/snap.sh)
//   VoiceToText --selftest            run the self-test on a /tmp store and quit with 0 or 1 (tools/selftest.sh)
//   vtt help                          the agent CLI (Agent/, linked to ~/.local/bin/vtt by build.sh)

/// Builds every part once and wires them together. The app, the agent
/// commands, the self-test, and snapshot mode all go through it.
final class Services {
    let store = Store()
    let permissions = Permissions()
    let hotkeys = HotkeyCenter.shared
    let loginItem = LoginItem()
    let dictation: Dictation
    /// Parakeet, kept loaded while it is selected. nil with the fakes.
    let parakeet: ParakeetTranscriber?
    let shortcutRecorder: ShortcutRecorder
    let hud: RecordingHUD
    /// The Mac's microphones, and the one dictation opens (settings.json `microphone`).
    let microphones = Microphones()
    let microphoneChoice: MicrophoneChoice
    private(set) var statusItem: StatusItem!
    private(set) var settingsWindow: SettingsWindow!

    init(recorder: AudioRecording, transcriber: Transcribing & SampleTranscribing, parakeet: ParakeetTranscriber? = nil,
         pasteboard: NSPasteboard, microphoneChoice: MicrophoneChoice = MicrophoneChoice()) {
        self.microphoneChoice = microphoneChoice
        self.parakeet = parakeet
        dictation = Dictation(store: store, recorder: recorder, transcriber: transcriber, paster: Paster(pasteboard: pasteboard))
        hud = RecordingHUD(dictation: dictation, permissions: permissions)
        shortcutRecorder = ShortcutRecorder(hotkeys: hotkeys, dictation: dictation)
        settingsWindow = SettingsWindow { [unowned self] in self }
        statusItem = StatusItem(dictation: dictation, hotkeys: hotkeys, permissions: permissions) { [unowned self] in settingsWindow.show() }
        dictation.onSettingsChange = { [unowned self] in microphoneChoice.uid = dictation.settings.microphone }
        dictation.onChange = { [unowned self] in
            hud.refresh()
            statusItem.refresh()
        }
        microphoneChoice.uid = dictation.settings.microphone
        dictation.ready = { [unowned self] in permissions.missing.isEmpty }
        permissions.variant = { [unowned self] in Parakeet.Variant(model: dictation.settings.model) ?? .ultra }
        // The fakes have no model: the self-test and snapshots set the residency by hand.
        if let parakeet {
            permissions.readResidency = { [unowned self] in parakeet.residency(of: dictation.settings.model) }
        }
        dictation.blocked = { [unowned self] in
            guard !permissions.missing.isEmpty else { return false }
            settingsWindow.show()
            return true
        }
        // The selected model's download state, before the first poll (the fakes never poll).
        permissions.refresh()
    }

    /// The real microphone, Parakeet, and the clipboard.
    static func live() -> Services {
        let parakeet = ParakeetTranscriber()
        // The recorder opens the microphone chosen in Settings, read each time it opens.
        let choice = MicrophoneChoice()
        return Services(recorder: MicRecorder(device: { choice.uid }), transcriber: parakeet, parakeet: parakeet,
                        pasteboard: .general, microphoneChoice: choice)
    }

    /// Fakes for the self-test and snapshots: no microphone, no model, a private pasteboard, silent.
    static func testing() -> Services {
        let services = Services(recorder: FakeRecorder(), transcriber: FakeTranscriber(),
                                pasteboard: NSPasteboard(name: NSPasteboard.Name("com.jmavila.voicetotext.selftest")))
        services.dictation.paster.postsPaste = false
        services.dictation.sounds.audible = false
        return services
    }

    /// The selected model loads (the first time, downloads); the other one is freed.
    /// Settings, the HUD, and `vtt status` show the result at once.
    func loadModel() {
        if let parakeet {
            // A failure (no network for the first download) shows in Settings; the next dictation loads again.
            Task { _ = try? await parakeet.load(dictation.settings.model); permissions.refresh() }
        }
        permissions.refresh()
    }

    func start() {
        loadModel()
        dictation.onSettingsChange = { [unowned self] in
            microphoneChoice.uid = dictation.settings.microphone
            loadModel()
        }
        permissions.startPolling()
        permissions.onChange = { [unowned self] in
            // Monitors added before Accessibility see nothing: add them again.
            if permissions.accessibility, !hotkeys.isRegistered { hotkeys.retry() }
            statusItem.refresh()
        }
        // A test copy (APP_STORE) never takes the global shortcut from the real app.
        if !Store.isOverridden {
            hotkeys.register(dictation.settings.shortcut) { [weak self] in
                guard let self else { return }
                Task { await self.dictation.toggle() }
            }
            // ⌥⌘ and the like fire on release: open the mic on the press, so the first words are heard.
            hotkeys.onEarly = { [weak self] event in
                guard let self else { return }
                if event == .pressed { dictation.openEarly() } else { dictation.dropEarly() }
            }
            dictation.onEarlyExpired = { [weak self] in self?.hotkeys.spoilTap() }
        } else {
            // Shows the saved one without registering it.
            _ = hotkeys.change(to: dictation.settings.shortcut)
        }
        statusItem.refresh()
        // Ask up front, not on the first dictation: macOS's mic prompt, then Settings with what is missing.
        if permissions.microphone == .notAsked { Task { _ = await permissions.requestMicrophone() } }
        if !permissions.missing.isEmpty { settingsWindow.show() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let services = SelfTest.requested || Snapshot.requested ? Services.testing() : Services.live()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AgentRouter.services = services
        SeedData.insertIfRequested(into: services)
        if SelfTest.runIfRequested(services: services) { return }
        if Snapshot.runIfRequested(services: services) { return }
        // After the checks above: a refused test run must not take over the real app's socket.
        guard AgentSocket.listen(handle: { await AgentRouter.handle($0) }) else {
            // Started from a terminal while the app runs: one copy owns the hotkey and the socket.
            print("VoiceToText is already running. Use `vtt help`.")
            NSApp.terminate(nil)
            return
        }
        services.start()
    }

    /// Opening the app again (Finder, Spotlight) opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        services.settingsWindow.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        services.parakeet?.unload()
        if SelfTest.requested { exit(SelfTest.exitCode) }
    }
}
