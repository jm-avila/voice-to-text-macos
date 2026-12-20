import AppKit
import Carbon.HIToolbox
import VoiceToTextKit

/// Self-test for agents: runs the app's real functions with a fake mic, a
/// fake transcriber, and a private pasteboard (never your clipboard, mic,
/// or OpenAI account), on a test store. Prints PASS or FAIL per check and
/// quits with exit code 0 or 1.
///   APP_STORE=/tmp/VoiceToText-self.store ~/Applications/VoiceToText.app/Contents/MacOS/VoiceToText --selftest
/// (tools/selftest.sh does this.) Add a check for every story with logic.
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    /// Read by AppDelegate.applicationWillTerminate.
    static var exitCode: Int32 = 0
    private static var failures = 0
    private static var count = 0

    /// True when the self-test runs (the app does not start normally).
    static func runIfRequested(services: Services) -> Bool {
        guard requested else { return false }
        // Print each line at once, so a crash keeps the lines before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        guard Store.isOverridden else {
            print("SELFTEST refused: set APP_STORE to a folder in /tmp")
            finish(code: 1)
            return true
        }
        Task {
            await run(services)
            services.dictation.paster.pasteboard.releaseGlobally()
            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
        return true
    }

    private static func run(_ services: Services) async {
        let dictation = services.dictation
        guard let recorder = dictation.recorder.base as? FakeRecorder,
              let transcriber = dictation.transcriber as? FakeTranscriber else {
            check("the self-test runs with the fake mic and transcriber", false)
            return
        }
        let paster = dictation.paster
        let store = services.store
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func historyFile() -> String { (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? "" }
        paster.canPaste = { true }
        // The test copy's own grants don't matter: S-013 turns them off on purpose.
        let permissions = services.permissions
        permissions.accessibility = true
        permissions.microphone = .granted

        // S-001 Press, talk, press: the text is pasted where the cursor is.
        recorder.startDelay = .milliseconds(300)
        transcriber.reply = .success("Hello from the self-test.")
        let starting = Task { await dictation.toggle() }
        await wait(0.1)
        check("S-002 the first press shows the mic opening", dictation.state == .starting)
        check("S-002 the HUD shows while the mic opens", services.hud.isVisible)
        check("S-002 the menu bar shows a dimmed mic", services.statusItem.symbolName == "mic")
        await dictation.toggle()
        check("S-003 a press while the mic opens is ignored", dictation.state == .starting)
        await starting.value
        check("S-002 once the mic is live, it records", dictation.state.name == "recording")
        check("S-002 Tink plays when the mic is live", dictation.sounds.lastCue == .start)
        check("S-012 the menu bar shows the level and the time, not a mic",
              services.statusItem.symbolName == "level" && services.statusItem.title.hasPrefix("0:0"))
        let hud = services.hud.window
        check("the HUD never takes focus or clicks", hud?.canBecomeKey == false && hud?.canBecomeMain == false
                && hud?.styleMask.contains(.nonactivatingPanel) == true && hud?.ignoresMouseEvents == true)

        transcriber.delay = .milliseconds(300)
        let stopping = Task { await dictation.toggle() }
        await wait(0.1)
        check("S-002 the second press transcribes", dictation.state == .transcribing)
        check("S-002 Pop plays on the second press", dictation.sounds.lastCue == .stop)
        check("S-012 the menu bar shows dots while transcribing", services.statusItem.symbolName == "dots"
                && services.statusItem.title.isEmpty)
        await dictation.toggle()
        check("S-003 a press while transcribing is ignored", dictation.state == .transcribing)
        await stopping.value
        check("S-001 the text is pasted", paster.last?.text == "Hello from the self-test." && paster.last?.pasted == true)
        check("S-004 the text stays on the clipboard", paster.pasteboard.string(forType: .string) == "Hello from the self-test.")
        check("S-001 the HUD says Pasted", dictation.notice == .pasted && services.hud.isVisible)
        check("S-012 the menu bar flashes a checkmark after the paste", services.statusItem.symbolName == "checkmark")
        check("S-001 back to ready", dictation.state == .idle)
        check("the transcriber got the recording, the default model (Parakeet), and no language",
              transcriber.calls.last?.file == store.recordingURL && transcriber.calls.last?.model == Parakeet.model
                && transcriber.calls.last?.language == nil)
        await wait(1.5)
        check("the HUD hides after the notice", !services.hud.isVisible)
        check("S-012 then the waveform, with no failure dot", services.statusItem.symbolName == "waveform" && !services.statusItem.hasFailureDot)

        // S-005 History, in the bash tool's format.
        let entries = HistoryLog.parse(historyFile())
        check("S-005 the transcript is saved to history.md", entries.last?.text == "Hello from the self-test.")
        check("S-005 with a timestamp header", historyFile().hasPrefix("## 20") && historyFile().contains("\n\nHello from the self-test.\n\n"))
        check("S-005 the menu's history matches the file", dictation.history == entries)

        // Without Accessibility the text is only copied.
        paster.canPaste = { false }
        transcriber.delay = .milliseconds(50)
        transcriber.reply = .success("Copied, not pasted.")
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        check("without Accessibility the text is copied and the HUD says so",
              paster.last?.pasted == false && dictation.notice == .copied
                && paster.pasteboard.string(forType: .string) == "Copied, not pasted.")
        paster.canPaste = { true }

        // S-004 Nothing heard: no paste, no history.
        let saved = dictation.history.count
        transcriber.reply = .success("")
        paster.pasteboard.clearContents()
        try? await dictation.start()
        let silent = try? await dictation.stop(paste: true)
        check("S-004 nothing heard pastes and saves nothing",
              silent == "" && dictation.notice == .nothingHeard && dictation.history.count == saved
                && paster.pasteboard.string(forType: .string) == nil)

        // S-006 Errors show, and the recording is kept for a retry.
        transcriber.reply = .failure(TranscriptionError.api(status: 401, message: "Incorrect API key provided"))
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        check("S-006 an API error shows in the HUD", dictation.notice == .error("API error 401: Incorrect API key provided"))
        check("S-006 and goes back to ready, with a retry", dictation.state == .idle && dictation.canRetry
                && FileManager.default.fileExists(atPath: store.recordingURL.path))
        transcriber.reply = .success("Second try worked.")
        let retried = try? await dictation.retry(paste: true)
        check("S-006 retry sends the kept recording and pastes", retried == "Second try worked." && !dictation.canRetry
                && paster.last?.text == "Second try worked.")

        // A new start replaces the kept recording: no retry offered after it.
        transcriber.reply = .failure(TranscriptionError.network("offline"))
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        recorder.failure = RecorderError.silent(.seconds(10))
        _ = try? await dictation.start()
        check("S-006 after a new start fails, the old recording is not offered for retry", !dictation.canRetry)
        transcriber.reply = .success("Second try worked.")

        recorder.failure = RecorderError.silent(.seconds(10))
        let micFailed = (try? await dictation.start()) == nil
        check("S-006 a mic that sends no audio shows an error and goes back to ready",
              micFailed && dictation.state == .idle && dictation.lastError?.contains("no audio") == true)
        recorder.failure = nil

        // S-009 Cancel throws the recording away.
        let calls = transcriber.calls.count
        try? await dictation.start()
        await dictation.cancel()
        check("S-009 cancel stops without transcribing", dictation.state == .idle && dictation.notice == .canceled
                && transcriber.calls.count == calls && !FileManager.default.fileExists(atPath: store.recordingURL.path))
        recorder.startDelay = .milliseconds(300)
        let opening = Task { try await dictation.start() }
        await wait(0.1)
        await dictation.cancel()
        let openedThenCanceled = (try? await opening.value) == nil
        check("S-009 cancel while the mic opens stops it once open", openedThenCanceled && dictation.state == .idle && !recorder.isRecording)
        recorder.startDelay = .milliseconds(50)

        // S-003 A press and an instant change of mind sends nothing.
        let sent = transcriber.calls.count
        recorder.duration = 0.1
        try? await dictation.start()
        let blink = try? await dictation.stop(paste: true)
        check("S-003 a recording under 0.3 s is not sent", blink == "" && transcriber.calls.count == sent
                && dictation.notice == .nothingHeard && dictation.state == .idle)
        recorder.duration = 1.5

        // S-005 The bash tool appends too: the menu and the CLI read the file again.
        try? store.appendHistory("Written by the bash tool.")
        services.statusItem.menuNeedsUpdate(NSMenu())
        check("S-005 an entry the bash tool appends shows in the menu", dictation.history.last?.text == "Written by the bash tool.")
        // A history.md that cannot be written is left as it is, never replaced.
        let fileBefore = historyFile()
        chmod(store.historyURL.path, 0o444)
        transcriber.reply = .success("Not saved.")
        try? await dictation.start()
        let unsaved = try? await dictation.stop(paste: false)
        chmod(store.historyURL.path, 0o644)
        check("S-005 when history.md is read-only, it keeps every entry and the error shows",
              unsaved == "Not saved." && historyFile() == fileBefore && dictation.lastError?.contains("history") == true)

        // S-007 Settings are saved and used.
        dictation.settings.language = "es"
        dictation.settings.model = "gpt-4o-mini-transcribe"
        check("S-007 settings are saved", Store(directory: store.directory).loadSettings()
                == DictationSettings(model: "gpt-4o-mini-transcribe", language: "es", sounds: true))
        dictation.settings.sounds = false
        let plays = dictation.sounds.plays
        try? await dictation.start()
        _ = try? await dictation.stop(paste: false)
        check("S-007 with sounds off, no cue plays", dictation.sounds.plays == plays)
        check("S-007 the model and language go to the transcriber",
              transcriber.calls.last?.model == "gpt-4o-mini-transcribe" && transcriber.calls.last?.language == "es")
        dictation.settings = DictationSettings()

        // S-008 Agent commands, through the same router the socket uses.
        func agent(_ command: String, _ args: [String: String] = [:]) async -> JSONObject {
            let reply = await AgentRouter.handle(JSON.data(["command": command, "args": args]))
            return (try? JSONSerialization.jsonObject(with: reply) as? JSONObject) ?? [:]
        }
        func result(_ reply: JSONObject) -> JSONObject? { reply["result"] as? JSONObject }
        let status = result(await agent("status"))
        check("S-008 status reports the state and settings",
              status?["state"] as? String == "idle" && status?["model"] as? String == Parakeet.model && status?["language"] as? String == "auto")
        transcriber.reply = .success("Said through the CLI.")
        let started = result(await agent("start"))
        check("S-008 start returns once recording", started?["state"] as? String == "recording" && dictation.state.name == "recording")
        let busy = await agent("start")
        check("S-008 a second start says already recording", (busy["error"] as? JSONObject)?["message"] as? String == "already recording")
        paster.pasteboard.clearContents()
        let stopped = result(await agent("stop"))
        check("S-008 stop returns the text and saves it, without pasting",
              stopped?["text"] as? String == "Said through the CLI." && dictation.history.last?.text == "Said through the CLI."
                && paster.pasteboard.string(forType: .string) == nil)
        let notRecording = await agent("stop")
        check("S-008 stop when idle says not recording", (notRecording["error"] as? JSONObject)?["message"] as? String == "not recording")
        let file = store.directory.appending(path: "memo.m4a")
        try? Data("memo".utf8).write(to: file)
        transcriber.reply = .success("A memo from a file.")
        let before = dictation.history.count
        let transcribed = result(await agent("transcribe", ["file": file.path]))
        check("S-008 transcribe reads any file and saves nothing",
              transcribed?["text"] as? String == "A memo from a file." && dictation.history.count == before
                && transcriber.calls.last?.file == file)
        let missing = await agent("transcribe", ["file": "/tmp/no-such-file.m4a"])
        check("S-008 a missing file is not_found", (missing["error"] as? JSONObject)?["code"] as? String == "not_found")
        let listed = result(await agent("history list", ["limit": "2"]))
        let listedEntries = listed?["entries"] as? [JSONObject]
        check("S-008 history list is newest first", listedEntries?.count == 2
                && listedEntries?.first?["text"] as? String == "Said through the CLI." && listed?["total"] as? Int == dictation.history.count)
        let badModel = await agent("settings update", ["model": "gpt-9", "sounds": "false"])
        check("S-008 a bad model changes no other setting",
              (badModel["error"] as? JSONObject)?["code"] as? String == "usage" && dictation.settings.sounds)
        let updated = result(await agent("settings update", ["language": "ES", "sounds": "false"]))
        check("S-008 settings update changes only what it is given",
              updated?["language"] as? String == "es" && dictation.settings.sounds == false && dictation.settings.model == Parakeet.model)
        _ = await agent("settings update", ["language": "auto", "sounds": "true"])
        check("S-008 language auto clears it", dictation.settings.languageCode == nil)

        // S-011 Change the shortcut: the next press with ⌃ or ⌥ becomes it, saved to settings.json.
        func press(_ keyCode: Int, _ flags: NSEvent.ModifierFlags, _ characters: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                             keyCode: UInt16(keyCode))!
        }
        let shortcuts = services.shortcutRecorder
        let optionD = Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: Shortcut.option | Shortcut.command, key: "D")
        check("S-011 a key press reads as the key printed on it", Shortcut(event: press(kVK_ANSI_D, [.option, .command], "∂")) == optionD,
              Shortcut(event: press(kVK_ANSI_D, [.option, .command], "∂")).symbols)
        check("S-011 ⌘ alone is refused (⌘W would close windows in every app)",
              Shortcut(event: press(kVK_ANSI_W, .command, "w")).problem != nil)
        check("S-011 ß stays one letter, other letters are capitals",
              Shortcut.name(keyCode: kVK_ANSI_Minus, plain: "ß") == "ß" && Shortcut.name(keyCode: kVK_ANSI_D, plain: "d") == "D")
        check("S-011 a private-use glyph (Help, keypad Clear) is no name",
              Shortcut.name(keyCode: kVK_Help, plain: "\u{F746}").isEmpty && Shortcut.name(keyCode: kVK_F13, plain: "\u{F710}") == "F13")
        check("S-011 Space has a name and no menu key",
              Shortcut(event: press(kVK_Space, .control, " ")).symbols == "⌃Space" && Shortcut(event: press(kVK_Space, .control, " ")).menuKey == "")
        check("S-011 a press is ignored until Change is clicked", !shortcuts.handle(press(kVK_ANSI_D, [.option, .command], "d")))
        shortcuts.start()
        check("S-011 Change starts recording", shortcuts.isRecording)
        check("S-011 a key with only ⇧ is refused and recording goes on",
              shortcuts.handle(press(kVK_ANSI_D, .shift, "D")) && shortcuts.problem != nil && shortcuts.isRecording
                && dictation.settings.shortcut == .standard)
        _ = shortcuts.handle(press(kVK_Escape, [], "\u{1b}"))
        check("S-011 Escape cancels and keeps the shortcut", !shortcuts.isRecording && dictation.settings.shortcut == .standard)
        shortcuts.start()
        _ = shortcuts.handle(press(kVK_ANSI_D, [.option, .command], "d"))
        check("S-011 the new shortcut is used and saved",
              !shortcuts.isRecording && shortcuts.problem == nil && services.hotkeys.combo == optionD
                && Store(directory: store.directory).loadSettings().shortcut == optionD)
        check("S-011 status reports the new shortcut", result(await agent("status"))?["shortcut"] as? String == "⌥⌘D")
        func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Option))!
        }
        shortcuts.start()
        _ = shortcuts.handle(flags(.option))
        _ = shortcuts.handle(flags([]))
        check("S-011 one modifier let go is not a shortcut yet", shortcuts.isRecording && shortcuts.problem == nil)
        _ = shortcuts.handle(flags([.shift, .command]))
        _ = shortcuts.handle(flags([]))
        check("S-011 ⇧⌘ alone is refused and recording goes on", shortcuts.isRecording && shortcuts.problem != nil)
        _ = shortcuts.handle(flags(.option))
        _ = shortcuts.handle(flags([.option, .command]))
        _ = shortcuts.handle(press(kVK_ANSI_D, [.option, .command], "d"))
        check("S-011 a key with the modifiers beats modifiers alone", services.hotkeys.combo == optionD && !shortcuts.isRecording)
        let optionCommand = Shortcut.modifiersOnly(Shortcut.option | Shortcut.command)
        shortcuts.start()
        for held: NSEvent.ModifierFlags in [.option, [.option, .command], .command, []] { _ = shortcuts.handle(flags(held)) }
        check("S-011 ⌥⌘ pressed and let go becomes the shortcut, saved",
              !shortcuts.isRecording && services.hotkeys.combo == optionCommand
                && Store(directory: store.directory).loadSettings().shortcut == optionCommand)
        check("S-011 status reports ⌥⌘", result(await agent("status"))?["shortcut"] as? String == "⌥⌘")
        shortcuts.reset()
        check("S-011 Reset goes back to ⌃.", services.hotkeys.combo == .standard
                && Store(directory: store.directory).loadSettings().shortcut == .standard)
        shortcuts.start()
        services.settingsWindow.show()
        services.settingsWindow.close()
        await wait(0.2)
        check("S-011 closing Settings stops recording", !shortcuts.isRecording)

        // S-012 The menu bar icon.
        let icon: StatusItem = services.statusItem
        transcriber.reply = .failure(TranscriptionError.api(status: 500, message: "Server down"))
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        check("S-012 a failure flashes ✕, then leaves a dot", icon.symbolName == "xmark" && icon.hasFailureDot)
        icon.menuWillOpen(NSMenu())
        icon.menuDidClose(NSMenu())
        check("S-012 opening the menu clears the dot", !icon.hasFailureDot)
        transcriber.reply = .success("Back.")
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        check("S-012 a good try after a failure has no dot", !icon.hasFailureDot && dictation.lastError == nil)
        await wait(1.5)
        check("S-012 the icon shows by default, and a click opens the menu", icon.isShown && !icon.clickDictates)
        let menuSettings = result(await agent("settings update", ["click-to-dictate": "true"]))
        check("S-012 settings update turns on click to dictate",
              menuSettings?["clickToDictate"] as? Bool == true && Store(directory: store.directory).loadSettings().clickToDictate)
        check("S-012 a click dictates, and the idle icon still shows", icon.clickDictates && icon.isShown)
        try? await dictation.start()
        check("S-012 the icon shows while recording", icon.isShown)
        await dictation.cancel()
        await wait(1.5)
        check("S-012 and stays after it, so Settings is a click away", icon.isShown)
        transcriber.reply = .failure(TranscriptionError.api(status: 500, message: "Server down"))
        try? await dictation.start()
        _ = try? await dictation.stop(paste: true)
        await wait(4.5)
        check("S-012 a failure shows its dot", icon.isShown && icon.hasFailureDot)
        icon.menuWillOpen(NSMenu())
        icon.menuDidClose(NSMenu())
        check("S-012 opening the menu clears the dot and keeps the icon", icon.isShown && !icon.hasFailureDot)
        _ = await agent("settings update", ["click-to-dictate": "false"])
        check("S-012 turned off: the menu is back and the icon shows", !icon.clickDictates && icon.isShown)

        // S-021 Pick the microphone.
        check("S-021 the microphone is the system's by default", dictation.settings.microphone.isEmpty
              && (services.inputStatus["chosen"] as? String) == "system")
        if let mic = services.microphones.all.first {
            let picked = result(await agent("settings update", ["microphone": mic.name]))
            check("S-021 settings update picks a microphone by name, and it is saved",
                  dictation.settings.microphone == mic.uid && Store(directory: store.directory).loadSettings().microphone == mic.uid
                    && services.microphoneChoice.uid == mic.uid
                    && ((picked?["input"] as? JSONObject)?["using"] as? String) == mic.name)
        }
        let unknown = result(await agent("settings update", ["microphone": "no such microphone 42"]))
        check("S-021 an unknown microphone is refused and changes nothing", unknown == nil
              && dictation.settings.microphone == (services.microphones.all.first?.uid ?? ""))
        dictation.settings.microphone = "gone-device-uid"
        check("S-021 a chosen microphone that is unplugged says so and falls back to the system's",
              services.inputStatus["connected"] as? Bool == false
                && (services.inputStatus["using"] as? String) == services.microphones.systemDefault?.name)
        _ = await agent("settings update", ["microphone": "system"])
        check("S-021 system goes back to the one macOS uses", dictation.settings.microphone.isEmpty && services.microphoneChoice.uid.isEmpty)
        // A file dropped on the icon.
        check("S-012 a drop takes audio, MP4 and QuickTime files only",
              StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.m4a")) && StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.mp3"))
                && StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.mov")) && StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.mp4"))
                && !StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.mkv")) && !StatusItem.audioFile(URL(fileURLWithPath: "/tmp/a.txt"))
                && !StatusItem.audioFile(URL(string: "https://example.com/a.m4a")!))
        transcriber.reply = .success("From a dropped file.")
        let droppedFile = store.directory.appending(path: "dropped.m4a")
        try? Data("memo".utf8).write(to: droppedFile)
        paster.pasteboard.clearContents()
        let dropped = try? await dictation.transcribeDropped(droppedFile)
        check("S-012 a dropped file is transcribed, saved, and copied, not pasted",
              dropped == "From a dropped file." && transcriber.calls.last?.file == droppedFile
                && dictation.history.last?.text == "From a dropped file." && dictation.notice == .copied
                && paster.pasteboard.string(forType: .string) == "From a dropped file.")
        await wait(1.5)

        // S-013 Missing access is asked for up front and shown, never found out after talking.
        permissions.accessibility = false
        let menu = NSMenu()
        icon.menuNeedsUpdate(menu)
        let fixItem = menu.items.first { $0.title == Permissions.Need.accessibility.menuTitle }
        check("S-013 the menu offers to allow Accessibility, first", fixItem != nil && menu.items.firstIndex { $0 === fixItem } ?? 99 < 3)
        icon.refresh()
        check("S-013 the icon keeps a dot and says what is missing", icon.needsAccess && icon.isShown)
        services.settingsWindow.close()
        let blockedFrom = transcriber.calls.count
        await dictation.toggle()
        check("S-013 the shortcut opens Settings instead of recording", dictation.state == .idle
                && services.settingsWindow.isVisible && transcriber.calls.count == blockedFrom)
        try? await dictation.start()
        check("S-013 the CLI still records (it pastes nothing)", dictation.state.name == "recording")
        await dictation.cancel()
        permissions.accessibility = true
        permissions.microphone = .denied
        check("S-013 a denied mic opens System Settings", permissions.missing == [.microphone] && permissions.fixTitle(.microphone) == "Open Settings")
        permissions.microphone = .granted
        icon.menuNeedsUpdate(menu)
        check("S-013 all allowed: no warning, and the shortcut records", !icon.needsAccess
                && !menu.items.contains { $0.title == Permissions.Need.accessibility.menuTitle })
        await dictation.toggle()
        check("S-013 with everything allowed the shortcut records", dictation.state.name == "recording")
        await dictation.cancel()
        services.settingsWindow.close()

        // S-014 The local model: pieces are transcribed while you talk; key-up only sends the rest.
        func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
            (0..<Int(seconds * Double(WAV.rate))).map { amplitude * sin(Float($0) * 2 * .pi * 220 / Float(WAV.rate)) }
        }
        dictation.settings.model = LocalWhisper.model
        dictation.settings.language = "es"
        transcriber.resetPieces()
        transcriber.pieceReply = .success("Una pieza.")
        let filesBefore = transcriber.calls.count
        try? await dictation.start()
        check("S-014 the local model asks the mic for its audio as it arrives", recorder.streamed)
        recorder.speak(tone(5, 0.3) + tone(1, 0.0005))
        await wait(0.3)
        check("S-014 a piece is transcribed during the dictation, in the chosen language",
              transcriber.pieces.count == 1 && transcriber.pieces.first?.language == "es")
        recorder.speak(tone(1, 0.3))
        let streamed = result(await agent("stop"))
        check("S-014 at key-up only the rest is sent, with the text before it as prompt, and no whole file",
              transcriber.pieces.count == 2 && transcriber.pieces.last?.prompt == "Una pieza." && transcriber.calls.count == filesBefore
                && streamed?["text"] as? String == "Una pieza. Una pieza." && streamed?["streamed"] as? Bool == true)
        check("S-014 stop reports key-up to text in ms", (streamed?["latencyMs"] as? Int).map { $0 >= 0 && $0 < 1000 } == true)

        transcriber.pieceReply = .failure(TranscriptionError.local("whisper-server: gone"))
        transcriber.reply = .success("The whole file.")
        try? await dictation.start()
        recorder.speak(tone(5, 0.3) + tone(1, 0.0005))
        await wait(0.3)
        check("S-014 a failed piece falls back to the whole file", (try? await dictation.stop(paste: false)) == "The whole file."
                && transcriber.calls.count == filesBefore + 1)

        transcriber.isReady = false
        try? await dictation.start()
        check("S-014 with the server not loaded yet, nothing streams", !recorder.streamed)
        _ = try? await dictation.stop(paste: false)
        transcriber.isReady = true
        dictation.settings.model = "gpt-4o-transcribe"
        try? await dictation.start()
        check("S-014 OpenAI models never stream", !recorder.streamed)
        await dictation.cancel()
        transcriber.pieceReply = .success("Piece.")

        // S-016 Parakeet: the whole dictation at key-up (no pieces), with its model id and the language as a hint.
        let beforeParakeet = dictation.settings
        dictation.settings.model = Parakeet.model
        dictation.settings.language = "es"
        transcriber.reply = .success("Desde Parakeet.")
        // S-017 From memory: the recorder's samples go to Parakeet at key-up, not the file.
        transcriber.sampleReply = .success("Desde la memoria.")
        let filesBeforeMemory = transcriber.calls.count
        transcriber.resetPieces()
        try? await dictation.start()
        check("S-017 Parakeet asks the mic for its audio as it arrives, and nothing streams to Whisper",
              recorder.streamed && transcriber.pieces.isEmpty)
        recorder.speak(tone(recorder.duration, 0.3))
        let memory = result(await agent("stop"))
        check("S-017 at key-up all the samples go to Parakeet in the chosen language, and the file is not read",
              memory?["text"] as? String == "Desde la memoria." && memory?["inMemory"] as? Bool == true
                && transcriber.sampleCalls.last?.count == Int(recorder.duration * Double(WAV.rate))
                && transcriber.sampleCalls.last?.language == "es" && transcriber.calls.count == filesBeforeMemory)
        try? await dictation.start()
        recorder.speak(tone(recorder.duration / 3, 0.3))
        check("S-017 with samples missing (a mic that dropped out) the whole file goes instead",
              (try? await dictation.stop(paste: false)) == "Desde Parakeet." && !dictation.lastInMemory
                && transcriber.calls.last?.model == Parakeet.model && transcriber.calls.last?.language == "es")
        transcriber.sampleReply = .failure(TranscriptionError.local("Parakeet: gone"))
        let memoryCalls = transcriber.sampleCalls.count
        try? await dictation.start()
        recorder.speak(tone(recorder.duration, 0.3))
        check("S-017 a failure from memory falls back to the file",
              (try? await dictation.stop(paste: false)) == "Desde Parakeet." && transcriber.sampleCalls.count == memoryCalls + 1
                && transcriber.calls.count == filesBeforeMemory + 2 && !dictation.lastInMemory)
        transcriber.sampleReply = .success("Desde la memoria.")
        try? await dictation.start()
        recorder.speak(tone(recorder.duration, 0.3))
        dictation.settings.model = "gpt-4o-transcribe"
        let switched = try? await dictation.stop(paste: false)
        check("S-017 a model picked during the dictation gets it, not Parakeet from memory",
              switched == "Desde Parakeet." && transcriber.calls.last?.model == "gpt-4o-transcribe"
                && transcriber.sampleCalls.count == memoryCalls + 1)
        dictation.settings.model = Parakeet.model
        check("S-016 Settings and the CLI offer Parakeet by name",
              DictationSettings.models.contains(Parakeet.model)
                && DictationSettings.modelName(Parakeet.model).hasPrefix("Parakeet"))
        transcriber.reply = .success("Hello from the fake transcriber.")
        dictation.settings = beforeParakeet

        // S-018 The mic opens on the press of a modifiers-only shortcut, so the first word is not lost.
        recorder.startDelay = .milliseconds(200)
        let opensBefore = recorder.starts
        dictation.openEarly()
        await wait(0.3)
        check("S-018 holding ⌥⌘ opens the mic, with nothing shown yet",
              recorder.isRecording && recorder.starts == opensBefore + 1 && dictation.state == .idle && !services.hud.isVisible)
        await dictation.toggle()
        check("S-018 letting go records with the mic already open: no second start, live at once",
              dictation.state.name == "recording" && recorder.starts == opensBefore + 1)
        _ = try? await dictation.stop(paste: false)
        let noticeBeforeDrop = dictation.notice
        dictation.openEarly()
        await wait(0.05)
        let opensBeforeDrop = recorder.starts
        dictation.dropEarly()
        dictation.openEarly()
        await dictation.dropEarly()?.value
        check("S-018 ⌥⌘ used for another shortcut closes the mic silently, and a press right after opens it again",
              !recorder.isRecording && dictation.state == .idle && dictation.notice == noticeBeforeDrop
                && recorder.starts == opensBeforeDrop + 1)
        let opensBeforeCLI = recorder.starts
        dictation.openEarly()
        await wait(0.05)
        _ = await agent("start")
        check("S-018 a CLI start during the hold opens its own mic, without the speech from before",
              dictation.state.name == "recording" && recorder.starts == opensBeforeCLI + 2)
        await dictation.cancel()
        // Held and never let go: the mic closes after the limit, and the tap is spoiled.
        var expired = false
        dictation.onEarlyExpired = { expired = true }
        let delayBefore = transcriber.delay
        let opensBeforeLimit = recorder.starts
        dictation.openEarly()
        await wait(0.3)
        let holding = result(await agent("status"))
        check("S-018 while held, status says priming (the state stays idle: nothing shows)",
              holding?["phase"] as? String == "priming" && holding?["state"] as? String == "idle")
        await wait(Double(Dictation.earlyLimit.components.seconds))
        check("S-018 held and never let go, the mic closes after the limit, and the tap is spoiled",
              !recorder.isRecording && recorder.starts == opensBeforeLimit + 1 && expired && dictation.phaseName == "idle")
        // A file dropped during the hold: that mic was not for it, so it closes at once.
        expired = false
        transcriber.delay = .seconds(1)
        dictation.openEarly()
        await wait(0.3)
        let droppedDuringHold = Task { try? await dictation.transcribeDropped(droppedFile) }
        await wait(0.1)
        check("S-018 a file dropped during the hold closes the early mic at once",
              !recorder.isRecording && !expired && dictation.state == .transcribing)
        _ = await droppedDuringHold.value
        transcriber.delay = .seconds(1)
        dictation.openEarly()
        let droppedThenReleased = Task { try? await dictation.transcribeDropped(droppedFile) }
        await wait(0.3)
        await dictation.toggle()
        await wait(0.1)
        check("S-018 let go while a file transcribes: nothing starts and the mic closes", !recorder.isRecording)
        _ = await droppedThenReleased.value
        transcriber.delay = delayBefore
        dictation.onEarlyExpired = {}
        dictation.ready = { false }
        let opensBeforeBlocked = recorder.starts
        dictation.openEarly()
        await wait(0.3)
        check("S-018 with the mic or paste not allowed, the press opens nothing",
              recorder.starts == opensBeforeBlocked)
        dictation.ready = { true }
        recorder.startDelay = .milliseconds(100)

        // One state machine: what each state allows is shown to agents, and a notice never covers a live dictation.
        transcriber.delay = .milliseconds(50)
        await wait(1.5)
        let idleStatus = result(await agent("status"))
        check("status lists what works now: idle", idleStatus?["actions"] as? [String] == ["start", "toggle"]
                && idleStatus?["phase"] as? String == "idle", "\(idleStatus?["actions"] ?? "")")
        try? await dictation.start()
        let recordingStatus = result(await agent("status"))
        check("status lists what works now: recording", recordingStatus?["actions"] as? [String] == ["stop", "toggle", "cancel"]
                && recordingStatus?["phase"] as? String == "recording")
        dictation.copy("An older one.")
        check("copying a Recent item while recording keeps the recording on the pill", dictation.notice == nil
                && dictation.state.name == "recording" && paster.pasteboard.string(forType: .string) == "An older one.")
        await dictation.cancel()
        await wait(1.5)
        // Cancel while transcribing: it stops waiting, and Retry sends it again.
        transcriber.delay = .seconds(1)
        transcriber.reply = .success("Too late.")
        try? await dictation.start()
        let waiting = Task { try? await dictation.stop(paste: false) }
        await wait(0.2)
        check("status lists what works now: transcribing", result(await agent("status"))?["actions"] as? [String] == ["cancel"])
        let canceledWait = result(await agent("cancel"))
        check("cancel while transcribing stops waiting at once, with Retry offered", canceledWait?["canceled"] as? Bool == true
                && dictation.state == .idle && dictation.notice == .canceled && dictation.retryable == .recording)
        let late = await waiting.value
        check("the canceled text is thrown away, not saved", late == nil && !dictation.history.contains { $0.text == "Too late." })
        transcriber.delay = .milliseconds(50)
        transcriber.reply = .success("Sent again.")
        let retriedByAgent = result(await agent("retry"))
        check("vtt retry sends it again", retriedByAgent?["text"] as? String == "Sent again." && dictation.retryable == nil)
        // A dropped file that failed: Retry sends that file, not the last recording.
        transcriber.reply = .failure(TranscriptionError.network("offline"))
        _ = try? await dictation.transcribeDropped(droppedFile)
        let afterDrop = NSMenu()
        icon.menuNeedsUpdate(afterDrop)
        let retryShown = result(await agent("status"))?["retry"] as? String
        check("a dropped file that failed is what Retry offers", dictation.retryable == .file(droppedFile)
                && afterDrop.items.contains { $0.title == "Retry dropped.m4a" } && retryShown == droppedFile.path)
        transcriber.reply = .success("The file again.")
        let fileAgain = try? await dictation.retry(paste: true)
        check("Retry sends the dropped file again and copies it", fileAgain == "The file again."
                && transcriber.calls.last?.file == droppedFile && dictation.retryable == nil && dictation.notice == .copied)
        await wait(1.5)
        // Waiting for Parakeet's download: the menu and status say so, and the menu can cancel.
        let settingsBeforeWait = dictation.settings
        dictation.settings.model = Parakeet.model
        permissions.parakeet = .loading
        transcriber.delay = .seconds(1)
        try? await dictation.start()
        let downloading = Task { try? await dictation.stop(paste: false) }
        await wait(0.2)
        let waitMenu = NSMenu()
        icon.menuNeedsUpdate(waitMenu)
        let expectedWait = Parakeet.status == .ready ? "Loading Parakeet Ultra…" : "Downloading Parakeet Ultra (610 MB)…"
        check("while Parakeet loads, the menu says so instead of Transcribing, and offers Cancel",
              waitMenu.items.contains { $0.title == expectedWait } && waitMenu.items.contains { $0.title == "Cancel Transcription" })
        check("and status says what it waits for", result(await agent("status"))?["waiting"] as? String == expectedWait)
        await dictation.cancel()
        _ = await downloading.value
        // The English one names itself, with its own size.
        dictation.settings.model = Parakeet.unifiedEnglish
        let unified = Parakeet.Variant.unifiedEnglish
        let unifiedWait = unified.status == .ready ? "Loading Parakeet Unified English…" : "Downloading Parakeet Unified English (\(unified.size))…"
        let unifiedStatus = result(await agent("status"))
        check("Parakeet Unified English, while it loads, says its own name", permissions.waiting(for: Parakeet.unifiedEnglish) == unifiedWait
              && (unifiedStatus?["models"] as? JSONObject)?[Parakeet.unifiedEnglish] != nil)
        dictation.settings.model = Parakeet.model
        permissions.parakeet = .failed("Parakeet: offline")
        let models = result(await agent("status"))?["models"] as? JSONObject
        check("a model that did not load says why in status",
              (models?[Parakeet.model] as? JSONObject)?["error"] as? String == "Parakeet: offline"
                && (models?[Parakeet.model] as? JSONObject)?["residency"] as? String == "failed")
        permissions.parakeet = .off
        transcriber.delay = .milliseconds(100)
        transcriber.reply = .success("Hello from the fake transcriber.")
        dictation.settings = settingsBeforeWait
        await wait(1.5)

        // S-015 One click between Spanish and English in the menu.
        let languages = NSMenu()
        icon.menuNeedsUpdate(languages)
        func languageItem(_ title: String) -> NSMenuItem? { languages.items.first { $0.title == title } }
        let english = languageItem(SettingsView.languageName("en"))
        check("S-015 the menu lists Español and English, the current one ticked",
              languageItem(SettingsView.languageName("es"))?.state == .on && english?.state == .off)
        english.map { _ = ($0.target as? NSObject)?.perform($0.action) }
        check("S-015 a click switches the language and saves it",
              dictation.settings.language == "en" && Store(directory: store.directory).loadSettings().language == "en")
        dictation.settings.language = "fr"
        icon.menuNeedsUpdate(languages)
        check("S-015 another language from Settings shows too, ticked", languageItem(SettingsView.languageName("fr"))?.state == .on)
        dictation.settings = DictationSettings()

        // S-020 Voice command mode: off unless turned on; one phrase starts, another stops, and neither is in the text.
        let voice = services.voice
        if let ears = voice.source as? FakeVoiceMic, let recognizer = voice.recognizer as? FakeRecognizer {
            let said = FakeVoiceMic.speech(seconds: 1)
            let pause = [Float](repeating: 0, count: WAV.rate)
            func voiceStatus() async -> JSONObject? { result(await agent("status"))?["voice"] as? JSONObject }
            recorder.startDelay = .milliseconds(50)
            recorder.failure = nil
            transcriber.delay = .milliseconds(50)
            check("S-020 voice commands are off by default, and the microphone is left alone",
                  !voice.isEnabled && voice.status == .off && !ears.isOpen && ears.opens == 0)
            let offCommand = await voice.hear("Start dictation")
            check("S-020 while off, a phrase does nothing", offCommand == nil && dictation.state == .idle)
            recognizer.prepareDelay = .milliseconds(300)
            dictation.settings.voiceCommands = true
            await wait(0.1)
            check("S-020 turning it on gets the speech model first", voice.status == .preparing && !ears.isOpen)
            await wait(0.5)
            check("S-020 then it listens, with the idle microphone open", voice.status == .listening && ears.isOpen
                    && voice.locales == ["en-US"] && recognizer.prepared == [["en-US"]])
            check("S-020 the switch is saved", Store(directory: store.directory).loadSettings().voiceCommands)
            var reported = await voiceStatus()
            check("S-020 status shows it on, listening, its permission and its phrases",
                  reported?["enabled"] as? Bool == true && reported?["listening"] as? Bool == true
                    && reported?["status"] as? String == "listening" && reported?["permission"] as? String == "notNeeded"
                    && (reported?["phrases"] as? JSONObject)?["stop"] as? [String] == VoicePhrases.standard.stop)
            let voiceMenu = NSMenu()
            icon.menuNeedsUpdate(voiceMenu)
            let voiceItem = voiceMenu.items.first { $0.title == "Voice Commands" }
            check("S-020 the menu ticks Voice Commands and lists the phrases",
                  voiceItem?.state == .on && voiceItem?.toolTip?.contains("empezar dictado") == true)

            // Idle: only the phrase alone, after a pause.
            recognizer.reply = "I told him to start dictation tomorrow."
            _ = await ears.play(said, realTime: false)
            await wait(0.2)
            check("S-020 normal speech with the words in it starts nothing",
                  voice.checked == 1 && voice.lastCommand == nil && dictation.state == .idle)
            let clips = recognizer.clips.count
            _ = await ears.play(FakeVoiceMic.speech(seconds: 6), realTime: false)
            await wait(0.2)
            check("S-020 a long stretch of talk is not even recognized", recognizer.clips.count == clips)
            recognizer.reply = "Start dictation."
            _ = await ears.play(said, realTime: false)
            await wait(0.4)
            check("S-020 the start phrase alone starts a dictation, as the shortcut does",
                  dictation.state.name == "recording" && services.hud.isVisible && services.statusItem.symbolName == "level"
                    && dictation.sounds.lastCue == .start)
            check("S-020 the listener let go of the microphone, and hears the recorder's audio",
                  !ears.isOpen && recorder.isRecording && recorder.streamed && voice.status == .listening)
            reported = await voiceStatus()
            let lastCommand = reported?["lastCommand"] as? JSONObject
            check("S-020 status has the last command heard",
                  lastCommand?["command"] as? String == "start" && lastCommand?["phrase"] as? String == "start dictation"
                    && lastCommand?["acted"] as? Bool == true)

            // Recording: the stop phrase at the end of what is said.
            recognizer.reply = "And then you start dictation."
            recorder.speak(said + pause)
            await wait(0.2)
            check("S-020 the start phrase said while recording changes nothing", dictation.state.name == "recording")
            recognizer.reply = "Stop dictation is what I say at the end."
            recorder.speak(said + pause)
            await wait(0.2)
            check("S-020 the stop phrase in the middle of a sentence does not stop", dictation.state.name == "recording")
            recognizer.reply = "Move our sync to Thursday at 4. Stop dictation."
            transcriber.sampleReply = .success("Move our sync to Thursday at 4. Stop dictation.")
            recorder.speak(said + pause)
            await wait(0.5)
            check("S-020 the stop phrase stops and pastes, without the phrase",
                  paster.last?.text == "Move our sync to Thursday at 4." && paster.last?.pasted == true
                    && dictation.state == .idle && dictation.notice == .pasted && dictation.sounds.lastCue == .stop)
            check("S-020 history has the text without the command", dictation.history.last?.text == "Move our sync to Thursday at 4.")
            await wait(0.3)
            check("S-020 back to idle it takes the microphone again", ears.isOpen && voice.status == .listening)

            // Cancel by voice, in Spanish.
            let kept = dictation.history.count
            recognizer.reply = "Start dictation."
            _ = await ears.play(said, realTime: false)
            await wait(0.4)
            recognizer.reply = "No, olvídalo. ¡Cancelar dictado!"
            recorder.speak(said + pause)
            await wait(0.4)
            check("S-020 the cancel phrase throws the recording away",
                  dictation.state == .idle && dictation.notice == .canceled && dictation.history.count == kept
                    && !recorder.isRecording && voice.lastCommand?.command == .cancel)

            // The shortcut and the voice live together.
            await wait(0.3)
            await dictation.toggle()
            check("S-020 the shortcut still starts, and takes the microphone from the listener",
                  dictation.state.name == "recording" && !ears.isOpen)
            let again = await voice.hear("Start dictation.")
            check("S-020 a start phrase during a shortcut's dictation is ignored", again == nil && dictation.state.name == "recording")
            transcriber.reply = .success("It ends with stop dictation.")
            transcriber.sampleReply = .success("It ends with stop dictation.")
            await dictation.toggle()
            check("S-020 stopped with the shortcut, the words stay as dictated", paster.last?.text == "It ends with stop dictation.")
            await dictation.toggle()
            recognizer.reply = "Thanks. Terminar dictado."
            transcriber.reply = .success("Thanks. Terminar dictado.")
            transcriber.sampleReply = .success("Thanks. Terminar dictado.")
            recorder.speak(said + pause)
            await wait(0.5)
            check("S-020 a dictation started with the shortcut stops by voice", paster.last?.text == "Thanks." && dictation.state == .idle)

            // From the CLI, with no audio: vtt voice say.
            let started = result(await agent("voice say", ["text": "Empezar dictado"]))
            check("S-020 vtt voice say starts as if heard",
                  started?["command"] as? String == "start" && started?["acted"] as? Bool == true && started?["state"] as? String == "recording")
            transcriber.reply = .failure(TranscriptionError.network("offline"))
            transcriber.sampleReply = .failure(TranscriptionError.network("offline"))
            let stopped = result(await agent("voice say", ["text": "That is all. Stop dictation."]))
            check("S-020 a voice stop that fails is kept for Retry", stopped?["command"] as? String == "stop" && dictation.canRetry)
            transcriber.reply = .success("That is all. Stop dictation.")
            let retried = try? await dictation.retry(paste: true)
            check("S-020 and Retry leaves the stop phrase out too", retried == "That is all.")
            let nothing = result(await agent("voice say", ["text": "Stop dictation"]))
            check("S-020 a stop phrase with nothing recording does nothing",
                  nothing?["command"] as? String == "stop" && nothing?["acted"] as? Bool == false && dictation.state == .idle)

            // The phrases are the person's.
            let custom = result(await agent("settings update", ["voice-start": "hola dictado, hey dictation"]))
            check("S-020 the phrases change from the CLI and are saved",
                  (custom?["voicePhrases"] as? JSONObject)?["start"] as? [String] == ["hola dictado", "hey dictation"]
                    && Store(directory: store.directory).loadSettings().voicePhrases.start == ["hola dictado", "hey dictation"])
            let old = await voice.hear("Start dictation")
            let new = await voice.hear("¡Hola, dictado!")
            check("S-020 the new phrase starts, the old one does not", old == nil && new?.acted == true && dictation.state.name == "recording")
            await dictation.cancel()
            let oneWord = await agent("settings update", ["voice-stop": "stop"])
            check("S-020 a one-word phrase is refused",
                  (oneWord["error"] as? JSONObject)?["code"] as? String == "usage" && dictation.settings.voicePhrases.stop == VoicePhrases.standard.stop)

            // The microphone not allowed: it says so and does not pretend.
            ears.usesMicrophone = true
            permissions.microphone = .denied
            await voice.sync().value
            reported = await voiceStatus()
            check("S-020 with the microphone denied it does not listen, and says why",
                  voice.status == .needsMicrophone && !ears.isOpen && reported?["listening"] as? Bool == false
                    && reported?["permission"] as? String == "denied" && permissions.fixTitle(.microphone) == "Open Settings")
            let deaf = await agent("voice say", ["text": "Start dictation"])
            check("S-020 and vtt voice say answers that it is not listening", (deaf["error"] as? JSONObject)?["code"] as? String == "invalid")
            permissions.microphone = .granted
            await voice.sync().value
            check("S-020 allowed again, it listens", voice.status == .listening && ears.isOpen)
            ears.usesMicrophone = false

            // Another language needs its speech model; a failed download shows, and Try Again gets it.
            recognizer.prepareDelay = .zero
            recognizer.prepareFailure = TranscriptionError.network("offline")
            dictation.settings.language = "es"
            await wait(0.3)
            reported = await voiceStatus()
            check("S-020 a speech model that did not download stops the listening and says why",
                  voice.status == .failed("Speech model: Request failed: offline") && !ears.isOpen
                    && (reported?["error"] as? String)?.contains("offline") == true, "\(voice.status)")
            recognizer.prepareFailure = nil
            voice.tryAgain()
            await wait(0.3)
            check("S-020 Try Again gets it: Spanish and English", voice.status == .listening && voice.locales == ["es-ES", "en-US"] && ears.isOpen)

            // Off: the microphone is released at once.
            let opensBefore = ears.opens
            dictation.settings.voiceCommands = false
            await wait(0.1)
            let stillPlays = await ears.play(said, realTime: false)
            check("S-020 turning it off releases the microphone at once and hears nothing",
                  voice.status == .off && !ears.isOpen && !stillPlays && ears.opens == opensBefore)
            try? await dictation.start()
            check("S-020 off, the recorder's audio is not listened to", dictation.state.name == "recording" && voice.ear.mode == .off)
            await dictation.cancel()
            transcriber.reply = .success("Hello from the fake transcriber.")
            transcriber.sampleReply = .success("From memory.")
            dictation.settings = DictationSettings()
            await wait(1.5)
        } else {
            check("S-020 the self-test runs with the fake listener", false)
        }

        // Every SF Symbol the app uses exists.
        let symbols = ["waveform", "mic", "mic.fill", "checkmark", "xmark", "checkmark.circle.fill", "doc.on.clipboard", "ear",
                       "xmark.circle", "xmark.circle.fill", "exclamationmark.triangle.fill"]
        let missingSymbols = symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        check("every SF Symbol exists", missingSymbols.isEmpty, missingSymbols.joined(separator: ", "))
        check("the system sounds exist", NSSound(named: "Tink") != nil && NSSound(named: "Pop") != nil)

        // S-007 Settings opens, and closing it keeps the app running.
        services.settingsWindow.show()
        await wait(0.5)
        check("Settings opens", services.settingsWindow.isVisible)
        services.settingsWindow.close()
        check("Settings closes, and the app keeps running", !services.settingsWindow.isVisible)
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        if !ok { failures += 1 }
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Quits through NSApp.terminate, never exit(), and closes sheets first:
    /// an open sheet refuses terminate, and the run would wait forever.
    static func finish(code: Int32) {
        exitCode = code
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
    }
}
