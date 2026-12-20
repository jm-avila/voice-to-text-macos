import AppKit
import ServiceManagement
import SwiftUI
import VoiceToTextKit

/// One small Settings window: what to dictate with, what it needs, where
/// the history is. Opened from the menu, ⌘, in the menu, or by opening the app again.
final class SettingsWindow {
    private let services: () -> Services
    private var window: NSWindow?

    init(services: @escaping () -> Services) {
        self.services = services
    }

    var nsWindow: NSWindow? { window }
    var isVisible: Bool { window?.isVisible == true }

    func show() {
        services().dictation.reloadHistory()
        let window = self.window ?? make()
        if !window.isVisible { window.center() }
        // A menu bar app is never active on its own; bring the window to the front.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    private func make() -> NSWindow {
        let services = services()
        let root = SettingsView(dictation: services.dictation, permissions: services.permissions, voice: services.voice,
                                microphones: services.microphones, hotkeys: services.hotkeys, recorder: services.shortcutRecorder, login: services.loginItem,
                                reloadModel: { services.syncServer() })
            .themed()
            .noInitialFocus()
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: controller)
        window.title = "VoiceToText Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        // Closing the window, or clicking another app, while it records a shortcut gives
        // the old one back: the local monitor only sees keys while Settings is key.
        // (SwiftUI's onDisappear does not run: the window only orders out.)
        let recorder = services.shortcutRecorder
        for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { recorder.cancel() }
            }
        }
        self.window = window
        return window
    }
}

/// Open at Login, through the system's login items.
@Observable
final class LoginItem {
    private(set) var isEnabled = SMAppService.mainApp.status == .enabled
    private(set) var needsApproval = SMAppService.mainApp.status == .requiresApproval
    private(set) var error: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isEnabled = SMAppService.mainApp.status == .enabled
        needsApproval = SMAppService.mainApp.status == .requiresApproval
    }
}

struct SettingsView: View {
    @Bindable var dictation: Dictation
    let permissions: Permissions
    let voice: VoiceControl
    let microphones: Microphones
    let hotkeys: HotkeyCenter
    let recorder: ShortcutRecorder
    let login: LoginItem
    /// Loads the selected local model again, after it failed.
    let reloadModel: () -> Void
    /// Looked up when the window opens: it asks Keychain through /usr/bin/security.
    @ViewState private var keyFound: Bool?

    var body: some View {
        Form {
            if !permissions.missing.isEmpty {
                Section {
                    ForEach(permissions.missing) { need in
                        LabeledContent {
                            Button(permissions.fixTitle(need)) { permissions.fix(need) }
                                .buttonStyle(.borderedProminent)
                        } label: {
                            Label(need.title, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.primary, .orange)
                            Text(need.why)
                        }
                    }
                } header: {
                    Text("Needed before you dictate")
                }
            }
            Section("Dictation") {
                LabeledContent("Shortcut") {
                    HStack(spacing: Space.sm) {
                        if recorder.isRecording {
                            Text("Type a shortcut…")
                                .foregroundStyle(.secondary)
                            Button("Cancel") { recorder.cancel() }
                        } else {
                            KeyCap(text: hotkeys.combo.symbols)
                            Button("Change…") { recorder.start() }
                            if hotkeys.combo != .standard {
                                Button("Reset") { recorder.reset() }
                                    .help("Back to \(Shortcut.standard.symbols)")
                            }
                        }
                    }
                }
                if let problem = recorder.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if hotkeys.isTaken {
                    LabeledContent {
                        Button("Try Again") { hotkeys.retry() }
                    } label: {
                        Label(hotkeys.combo == .standard
                              ? "Another app uses \(hotkeys.combo.symbols), maybe the Hammerspoon version. Turn it off there."
                              : "Another app uses \(hotkeys.combo.symbols). Turn it off there, or change the shortcut.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Picker("Model", selection: $dictation.settings.model) {
                    ForEach(DictationSettings.models, id: \.self) { Text(DictationSettings.modelName($0)).tag($0) }
                }
                Picker("Language", selection: $dictation.settings.language) {
                    ForEach(DictationSettings.languages, id: \.self) { Text(Self.languageName($0)).tag($0) }
                }
                MicrophoneRow(dictation: dictation, microphones: microphones)
                Toggle(isOn: $dictation.settings.sounds) {
                    Text("Sounds")
                    Text("Tink when the mic is live, Pop when it stops.")
                }
                Toggle(isOn: $dictation.settings.clickToDictate) {
                    Text("Click Icon to Dictate")
                    Text("Right-click or ⌥-click the icon for the menu.")
                }
                VoiceRows(dictation: dictation, permissions: permissions, voice: voice)
                Toggle("Open at Login", isOn: Binding(get: { login.isEnabled }, set: { login.set($0) }))
                if login.needsApproval || login.error != nil {
                    Text(login.error ?? "Allow VoiceToText in System Settings › General › Login Items.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("OpenAI key") {
                    switch keyFound {
                    case nil: ProgressView().controlSize(.small)
                    case true?: Status(ok: true, text: "In Keychain")
                    case false?: Status(ok: false, text: "Missing")
                    }
                }
                LabeledContent("Whisper (local)") {
                    switch (permissions.localModel, permissions.whisper) {
                    case (_, .loading): Loading(text: "Loading…")
                    case (_, .failed(let reason)): Failed(reason: reason, retry: reloadModel)
                    case (.ready, .ready): Status(ok: true, text: "Loaded")
                    case (.ready, _): Status(ok: true, text: "Downloaded")
                    case (.noModel, _): Status(ok: false, text: "Not downloaded")
                    case (.noCLI, _): Status(ok: false, text: "Needs whisper.cpp")
                    }
                }
                LabeledContent("\(permissions.parakeetVariant().name) (local)") {
                    switch (permissions.parakeetModel, permissions.parakeet) {
                    case (.ready, .loading): Loading(text: "Loading…")
                    case (.noModel, .loading): Loading(text: "Downloading \(permissions.parakeetVariant().size)…")
                    case (_, .failed(let reason)): Failed(reason: reason, retry: reloadModel)
                    case (.ready, .ready): Status(ok: true, text: "Loaded")
                    case (.ready, _): Status(ok: true, text: "Downloaded")
                    case (.noModel, _): Status(ok: false, text: "Not downloaded")
                    }
                }
                // Missing ones are at the top, with their button.
                if permissions.microphone == .granted {
                    LabeledContent("Microphone") { Status(ok: true, text: "Allowed") }
                }
                if permissions.accessibility {
                    LabeledContent("Accessibility") { Status(ok: true, text: "Allowed") }
                }
            } header: {
                Text("Access")
            } footer: {
                Text(footer)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent(dictation.history.count == 1 ? "1 transcript" : "\(dictation.history.count) transcripts") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([dictation.store.historyURL])
                    }
                    .disabled(dictation.history.isEmpty)
                }
            } header: {
                Text("History")
            }
        }
        .formStyle(.grouped)
        // Every row shows without scrolling on a 13" screen.
        .fitsContent(max: 860)
        .frame(width: 480)
        .task { keyFound = await Task.detached { APIKey.read() != nil }.value }
    }

    /// The one hint that matters most for the model in use.
    private var footer: String {
        let local = dictation.settings.model == LocalWhisper.model
        if let reason = (local ? permissions.whisper : Parakeet.models.contains(dictation.settings.model) ? permissions.parakeet : .off).error {
            // The reason names the model: "Parakeet: The Internet connection appears to be offline."
            return "\(reason.trimmingCharacters(in: CharacterSet(charactersIn: "."))). Try Again loads it again."
        }
        if local, permissions.localModel != .ready {
            return "For the local model, run VoiceToText/tools/get-model.sh (whisper.cpp and 1.6 GB of model)."
        }
        let parakeet = Parakeet.Variant(model: dictation.settings.model)
        if let parakeet, permissions.parakeetModel != .ready {
            return "\(parakeet.name) downloads once (\(parakeet.size)) when you pick it. A dictation waits for it, or tries again."
        }
        if !local, parakeet == nil, keyFound == false { return "Add your key: secret set OPENAI_API_KEY -p openai --clip" }
        return "Accessibility lets VoiceToText paste. Without it, press ⌘V yourself."
    }

    static func languageName(_ code: String) -> String {
        code.isEmpty ? "Detect automatically" : Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }
}

/// Voice command mode: the switch and, while it is on, whether it hears and the phrases.
private struct VoiceRows: View {
    @Bindable var dictation: Dictation
    let permissions: Permissions
    let voice: VoiceControl
    /// What is typed, by command. Saved as it changes, when it can be used.
    @ViewState private var drafts: [VoiceCommand: String] = [:]

    var body: some View {
        @Bindable var voice = voice
        Toggle(isOn: $dictation.settings.voiceCommands) {
            Text("Voice Commands")
            Text(caption)
        }
        if dictation.settings.voiceCommands {
            // What stops it from listening, with the button that fixes it.
            switch voice.status {
            case .needsMicrophone:
                LabeledContent("Microphone") {
                    HStack(spacing: Space.sm) {
                        Status(ok: false, text: "Not allowed")
                        Button(permissions.fixTitle(.microphone)) { permissions.fix(.microphone) }
                    }
                }
            case .failed(let reason):
                LabeledContent("Speech model") { Failed(reason: reason, retry: voice.tryAgain) }
            case .off, .preparing, .listening:
                EmptyView()
            }
            DisclosureGroup(isExpanded: $voice.showsPhrases) {
                ForEach(VoiceCommand.allCases, id: \.self) { command in
                    TextField(Self.title(command), text: draft(command), prompt: Text(command == .cancel ? "None" : ""))
                        .padding(.top, Space.sm)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Text("Several phrases: separate them with commas. Say start alone, after a pause. Stop and cancel end what you say, and are left out of the text.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Space.sm)
            } label: {
                LabeledContent("Phrases") {
                    Text(summary).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Under the switch: what it does, or, while on, whether it hears.
    private var caption: String {
        guard dictation.settings.voiceCommands else { return "Say a phrase to start and stop. Keeps the microphone on." }
        return switch voice.status {
        case .listening: "Listening. The microphone stays on."
        case .off, .preparing: "Getting the speech model…"
        case .needsMicrophone: "Not listening: the microphone is not allowed."
        case .failed: "Not listening: the speech model did not load."
        }
    }

    /// The first way to start and to stop.
    private var summary: String {
        let phrases = dictation.settings.voicePhrases
        return [phrases.start.first, phrases.stop.first].compactMap { $0 }.joined(separator: " · ")
    }

    static func title(_ command: VoiceCommand) -> String {
        switch command {
        case .start: "Start"
        case .stop: "Stop and Paste"
        case .cancel: "Cancel"
        }
    }

    /// What is typed, with the saved phrases under it.
    private var typed: VoicePhrases {
        var phrases = dictation.settings.voicePhrases
        for (command, text) in drafts { phrases[command] = VoicePhrases.parse(text) }
        return phrases
    }

    /// Why what is typed is not saved (the saved phrases stay in use).
    private var problem: String? { typed.problem }

    private func draft(_ command: VoiceCommand) -> Binding<String> {
        Binding {
            // The saved phrases, unless what is typed says something else (or can't be used yet).
            let saved = dictation.settings.voicePhrases[command]
            if let text = drafts[command], VoicePhrases.parse(text) == saved || typed.problem != nil { return text }
            return VoicePhrases.list(saved)
        } set: { text in
            drafts[command] = text
            let phrases = typed
            if phrases.problem == nil, phrases != dictation.settings.voicePhrases { dictation.settings.voicePhrases = phrases }
        }
    }
}

/// A model loading: a small spinner and what it is doing.
private struct Loading: View {
    var text: String

    var body: some View {
        HStack(spacing: Space.sm) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

/// A model that did not load, why (on hover and in the footer), and a button to load it again.
private struct Failed: View {
    var reason: String
    var retry: () -> Void

    var body: some View {
        HStack(spacing: Space.sm) {
            Status(ok: false, text: "Did not load").help(reason)
            Button("Try Again", action: retry)
        }
    }
}

private struct Status: View {
    var ok: Bool
    var text: String

    var body: some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(.secondary, ok ? .green : .red)
    }
}

/// A key as printed on the keyboard: ⌃.
struct KeyCap: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.body.monospaced().weight(.medium))
            .padding(.horizontal, Space.sm)
            .padding(.vertical, 2)
            .background(.quaternary, in: .rect(cornerRadius: 4))
    }
}

/// Which microphone to record from: the one macOS uses, or one picked here.
/// A Bluetooth headset gets a note: it opens slowly and plays at call quality while it records.
private struct MicrophoneRow: View {
    @Bindable var dictation: Dictation
    let microphones: Microphones

    var body: some View {
        let chosen = dictation.settings.microphone
        let using = microphones.using(chosen)
        Picker(selection: $dictation.settings.microphone) {
            Text(microphones.systemDefault.map { "System Default (\($0.name))" } ?? "System Default").tag("")
            Divider()
            ForEach(microphones.all, id: \.uid) { Text($0.name).tag($0.uid) }
            if !chosen.isEmpty, microphones.name(chosen) == nil {
                Text("Not connected: using the system default").tag(chosen)
            }
        } label: {
            Text("Microphone")
            if using?.isBluetooth == true {
                Text("Bluetooth: about 3 s to open, and call-quality sound.")
            }
        }
    }
}
