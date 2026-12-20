import Foundation
import VoiceToTextKit

/// What agents (and you, from a terminal) can do with VoiceToText. The CLI,
/// `vtt help`, and the MCP server all read this list.
enum AgentCommands {
    static let all: [AgentCommand] = [
        AgentCommand(name: "status", summary: "What the app is doing, its settings, and whether it has the key, the mic, and Accessibility.",
                     example: "vtt status --json", readOnly: true) { _, services in
            services.dictation.reloadHistory()
            var status = services.agentStatus
            // /usr/bin/security can wait on a locked keychain: never on the main thread.
            status["openAIKey"] = await Task.detached { APIKey.read() }.value == nil ? "missing" : "found"
            return status
        },
        AgentCommand(name: "start", summary: "Start recording the microphone. Returns once the mic is live: talk after that.",
                     example: "vtt start") { _, services in
            try await services.dictation.start()
            return ["state": services.dictation.state.name]
        },
        AgentCommand(name: "stop", summary: "Stop recording, transcribe, save to history, and print the text. --paste also pastes it into the front app.",
                     params: [.init(name: "paste", kind: .boolean, help: "also paste the text into the app in front")],
                     example: "vtt stop --json") { args, services in
            let text = try await services.dictation.stop(paste: try args.bool("paste") ?? false)
            var reply: JSONObject = ["text": text, "saved": !text.isEmpty, "streamed": services.dictation.lastStreamed,
                                     "inMemory": services.dictation.lastInMemory]
            // Key-up to text, in milliseconds: how fast it felt.
            if !text.isEmpty, let latency = services.dictation.lastLatency {
                reply["latencyMs"] = Int((Double(latency.components.attoseconds) / 1e15 + Double(latency.components.seconds) * 1000).rounded())
            }
            return reply
        },
        AgentCommand(name: "toggle", summary: "Start when idle; stop, transcribe, and print the text when recording.",
                     example: "vtt toggle") { _, services in
            let dictation = services.dictation
            guard dictation.allows(.stop) else {
                // Busy while the mic opens or it transcribes: start says so.
                try await dictation.start()
                return ["state": dictation.state.name]
            }
            let text = try await dictation.stop(paste: false)
            return ["state": dictation.state.name, "text": text]
        },
        AgentCommand(name: "cancel", summary: "Stop recording and throw the audio away. While transcribing, stop waiting (Retry sends it again).",
                     example: "vtt cancel") { _, services in
            ["canceled": await services.dictation.cancel()]
        },
        AgentCommand(name: "retry", summary: "Send the last failed (or canceled) recording or dropped file again, and print the text. --paste also pastes a recording.",
                     params: [.init(name: "paste", kind: .boolean, help: "also paste the text into the app in front")],
                     example: "vtt retry --json") { args, services in
            let text = try await services.dictation.retry(paste: try args.bool("paste") ?? false)
            return ["text": text, "saved": !text.isEmpty]
        },
        AgentCommand(name: "transcribe", summary: "Transcribe an audio file (m4a, mp3, wav, …) with the current model and language. Not saved to history.",
                     params: [.init(name: "file", required: true, positional: true, isPath: true, help: "the audio file")],
                     example: "vtt transcribe ~/Desktop/memo.m4a --json") { args, services in
            let path = try args.required("file")
            guard FileManager.default.fileExists(atPath: path) else { throw AgentError.notFound("no audio file: \(path)") }
            return ["text": try await services.dictation.transcribe(file: URL(fileURLWithPath: path))]
        },
        AgentCommand(name: "history list", summary: "Saved transcripts, newest first.",
                     params: [.init(name: "limit", kind: .integer, help: "how many (default 10)")],
                     example: "vtt history list --limit 3 --json", readOnly: true) { args, services in
            let limit = try args.int("limit", default: 10)
            guard limit > 0 else { throw AgentError.usage("--limit must be 1 or more") }
            services.dictation.reloadHistory()
            let history = services.dictation.history
            return ["entries": history.suffix(limit).reversed().map { ["date": $0.date, "text": $0.text] },
                    "total": history.count, "file": services.store.historyURL.path]
        },
        AgentCommand(name: "voice say", summary: "Act on recognized words as if the voice command listener just heard them (no microphone). Voice commands must be on.",
                     params: [.init(name: "text", required: true, positional: true, help: "what was heard, like \"start dictation\"")],
                     example: "vtt voice say \"start dictation\" --json") { args, services in
            let text = try args.required("text")
            let voice = services.voice
            try await Self.waitForVoice(voice)
            var reply: JSONObject = ["heard": text, "acted": false, "state": services.dictation.state.name]
            if let command = await voice.hear(text) {
                reply["command"] = command.command.rawValue
                reply["phrase"] = command.phrase
                reply["acted"] = command.acted
                reply["state"] = services.dictation.state.name
            }
            return reply
        },
        AgentCommand(name: "voice hear", summary: "Play an audio file into the voice command listener as if the microphone heard it. Test copies only (APP_STORE with APP_FAKE_MIC), while idle.",
                     params: [.init(name: "file", required: true, positional: true, isPath: true, help: "the audio file")],
                     example: "vtt voice hear /tmp/start.aiff --json") { args, services in
            let path = try args.required("file")
            guard FileManager.default.fileExists(atPath: path) else { throw AgentError.notFound("no audio file: \(path)") }
            guard let mic = services.voice.source as? FakeVoiceMic else {
                throw AgentError.invalid("only a test copy has a fake microphone: start it with APP_STORE and APP_FAKE_MIC")
            }
            try await Self.waitForVoice(services.voice)
            guard mic.isOpen else { throw AgentError.invalid("a dictation is running: its audio comes from APP_FAKE_MIC") }
            let samples = try FileRecorder.read(URL(fileURLWithPath: path))
            let before = services.voice.checked
            let began = Date.now
            let played = await mic.play(samples)
            // The pause after it ends the utterance; the recognizer takes a moment more.
            for _ in 0 ..< 20 where played && services.voice.checked == before { try? await Task.sleep(for: .milliseconds(50)) }
            var reply: JSONObject = ["seconds": (Double(samples.count) / Double(WAV.rate) * 10).rounded() / 10, "played": played,
                                     "checked": services.voice.checked - before, "state": services.dictation.state.name]
            // Only a command this file set off: an older one is in `vtt status`.
            if let command = services.voice.lastCommand, command.date >= began { reply["command"] = Self.voiceCommand(command) }
            return reply
        },
        AgentCommand(name: "settings update", summary: "Change the model, the language, the sounds, the menu bar icon, or voice commands. Only the options you give change.",
                     params: [.init(name: "model", help: DictationSettings.models.joined(separator: ", ")),
                              .init(name: "language", help: "a two-letter ISO 639-1 code like en or es, or auto to detect it"),
                              .init(name: "sounds", kind: .boolean, help: "Tink when the mic is live, Pop when it stops"),
                              .init(name: "click-to-dictate", kind: .boolean, help: "a click on the menu bar icon starts and stops dictation"),
                              .init(name: "microphone", help: "the microphone's name (or part of it) or UID, or system for the one macOS uses"),
                              .init(name: "voice-commands", kind: .boolean, help: "listen for the spoken phrases (keeps the microphone on)"),
                              .init(name: "voice-start", help: "the phrases that start a dictation, separated by commas"),
                              .init(name: "voice-stop", help: "the phrases that stop and paste, separated by commas"),
                              .init(name: "voice-cancel", help: "the phrases that cancel, separated by commas (\"\" for none)")],
                     example: "vtt settings update --language es --json") { args, services in
            // Check every option before changing anything.
            var settings = services.dictation.settings
            if let model = args.string("model") {
                guard DictationSettings.models.contains(model) else {
                    throw AgentError.usage("unknown model \"\(model)\". Use one of: \(DictationSettings.models.joined(separator: ", "))")
                }
                settings.model = model
            }
            if let language = args.string("language")?.lowercased() {
                guard language == "auto" || language.wholeMatch(of: /[a-z]{2}/) != nil else {
                    throw AgentError.usage("--language takes a two-letter code like en or es, or auto")
                }
                settings.language = language == "auto" ? "" : language
            }
            if let sounds = try args.bool("sounds") { settings.sounds = sounds }
            if let click = try args.bool("click-to-dictate") { settings.clickToDictate = click }
            if let microphone = args.string("microphone") { settings.microphone = try Self.microphone(microphone, in: services.microphones) }
            if let voice = try args.bool("voice-commands") { settings.voiceCommands = voice }
            for command in VoiceCommand.allCases {
                if let list = args.string("voice-\(command.rawValue)") { settings.voicePhrases[command] = VoicePhrases.parse(list) }
            }
            if let problem = settings.voicePhrases.problem { throw AgentError.usage(problem) }
            services.dictation.settings = settings
            return ["model": settings.model, "language": settings.languageCode ?? "auto", "sounds": settings.sounds,
                    "clickToDictate": settings.clickToDictate, "input": services.inputStatus,
                    "voiceCommands": settings.voiceCommands, "voicePhrases": Self.voicePhrases(settings.voicePhrases)]
        },
    ]
}

extension AgentCommands {
    /// Turning voice commands on gets the speech model first: wait for that, briefly.
    static func waitForVoice(_ voice: VoiceControl) async throws {
        guard voice.isEnabled else { throw AgentError.invalid("voice commands are off. Turn them on: vtt settings update --voice-commands true") }
        for _ in 0 ..< 100 where voice.status == .preparing || voice.status == .off { try? await Task.sleep(for: .milliseconds(100)) }
        guard voice.isListening else { throw AgentError.invalid("voice commands are not listening: \(voice.status.name)") }
    }

    static func voicePhrases(_ phrases: VoicePhrases) -> JSONObject {
        ["start": phrases.start, "stop": phrases.stop, "cancel": phrases.cancel]
    }

    static func voiceCommand(_ command: VoiceControl.Command) -> JSONObject {
        ["command": command.command.rawValue, "phrase": command.phrase, "text": command.text, "acted": command.acted,
         "at": JSON.date(command.date)]
    }
}

extension AgentCommands {
    /// "system" (or "") is the one macOS uses; otherwise a UID, an exact name, or the one name that contains it.
    static func microphone(_ given: String, in microphones: Microphones) throws -> String {
        let wanted = given.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty || wanted.lowercased() == "system" { return "" }
        microphones.refresh()
        let all = microphones.all
        if let found = all.first(where: { $0.uid == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return found.uid }
        let matches = all.filter { $0.name.localizedCaseInsensitiveContains(wanted) }
        if matches.count == 1 { return matches[0].uid }
        let names = all.map { "\"\($0.name)\"" }.joined(separator: ", ")
        throw AgentError.usage(matches.isEmpty ? "no microphone called \"\(wanted)\". Use system or one of: \(names)"
                                               : "\"\(wanted)\" matches more than one microphone. Use one of: \(names)")
    }
}

extension Services {
    /// The microphone for `vtt status`: the choice, the one it opens now, and the ones there are.
    var inputStatus: JSONObject {
        let chosen = dictation.settings.microphone
        var status: JSONObject = [
            "chosen": chosen.isEmpty ? "system" : (microphones.name(chosen) ?? chosen),
            "connected": chosen.isEmpty || microphones.name(chosen) != nil,
            "devices": microphones.all.map { ["name": $0.name, "uid": $0.uid, "bluetooth": $0.isBluetooth] as JSONObject },
        ]
        if let using = microphones.using(chosen) {
            status["using"] = using.name
            // About 3 s to open, and the headset plays at call quality while it is open.
            status["bluetooth"] = using.isBluetooth
        }
        return status
    }

    /// Voice command mode for `vtt status`: on or off, whether it hears, and what it heard last.
    var voiceStatus: JSONObject {
        var status: JSONObject = [
            "enabled": voice.isEnabled,
            "listening": voice.isListening,
            "status": voice.status.name,
            // The only permission it uses. Apple's on-device speech needs none of its own.
            "permission": voice.source.usesMicrophone ? permissions.microphone.rawValue : "notNeeded",
            "locales": voice.locales,
            "phrases": AgentCommands.voicePhrases(dictation.settings.voicePhrases),
            "checked": voice.checked,
            "lastHeard": voice.lastHeard,
        ]
        if case .failed(let reason) = voice.status { status["error"] = reason }
        if let command = voice.lastCommand { status["lastCommand"] = AgentCommands.voiceCommand(command) }
        return status
    }

    var agentStatus: JSONObject {
        let dictation = self.dictation
        let parakeetVariant = permissions.parakeetVariant()
        // Live from the transcriber when it exists; the fakes' values (the selected one's) otherwise.
        func parakeetModel(_ variant: Parakeet.Variant) -> JSONObject {
            let fake = variant == parakeetVariant ? permissions.parakeet : .off
            return Self.model(installed: variant.status.rawValue, parakeet?.residency(of: variant.model) ?? fake)
        }
        var status: JSONObject = [
            "state": dictation.state.name,
            // With the unseen one: "priming" while a held ⌥⌘ opens the mic before it fires.
            "phase": dictation.phaseName,
            // The commands that work right now. Anything else answers busy, not recording, or nothing to retry.
            "actions": Self.actions(dictation),
            "model": dictation.settings.model,
            "language": dictation.settings.languageCode ?? "auto",
            "sounds": dictation.settings.sounds,
            "clickToDictate": dictation.settings.clickToDictate,
            "input": inputStatus,
            "microphone": permissions.microphone.rawValue,
            "accessibility": permissions.accessibility,
            "shortcut": hotkeys.combo.symbols,
            "shortcutRegistered": hotkeys.isRegistered,
            "voice": voiceStatus,
            "history": dictation.history.count,
            "historyFile": store.historyURL.path,
            "canRetry": dictation.canRetry,
            "localModel": LocalWhisper.status.rawValue,
            // Loaded and waiting: no model load at key-up, and dictations stream.
            "localModelLoaded": server?.isReady ?? false,
            // The selected Parakeet's (Ultra's when another model is selected).
            "parakeetModel": parakeetVariant.status.rawValue,
            "parakeetLoaded": parakeet.map { $0.loadedModel == parakeetVariant.model } ?? false,
            "models": [
                // The models themselves when they exist (live, not the last poll); the fakes' values otherwise.
                LocalWhisper.model: Self.model(installed: LocalWhisper.status.rawValue, server?.residency ?? permissions.whisper),
                Parakeet.model: parakeetModel(.ultra),
                Parakeet.unifiedEnglish: parakeetModel(.unifiedEnglish),
            ],
        ]
        switch dictation.retryable {
        case .recording?: status["retry"] = "recording"
        case .file(let file)?: status["retry"] = file.path
        case nil: break
        }
        if let outcome = dictation.lastOutcome { status["lastOutcome"] = outcome.name }
        if case .recording = dictation.state { status["recordingSeconds"] = (dictation.elapsed * 10).rounded() / 10 }
        if let error = dictation.lastError { status["lastError"] = error }
        if let waiting = permissions.waiting(for: dictation.settings.model), dictation.state == .transcribing {
            status["waiting"] = waiting
        }
        if FileManager.default.fileExists(atPath: store.recordingURL.path) { status["lastRecording"] = store.recordingURL.path }
        return status
    }

    /// toggle is in the list whenever start or stop is.
    static func actions(_ dictation: Dictation) -> [String] {
        let allowed = dictation.allowedActions
        var names = allowed.map(\.rawValue)
        if allowed.contains(.start) || allowed.contains(.stop) {
            names.insert("toggle", at: names.firstIndex(of: "cancel") ?? names.firstIndex(of: "retry") ?? names.endIndex)
        }
        return names
    }

    /// Downloaded (installed), and whether it is in memory now; why it failed to load.
    static func model(installed: String, _ residency: ModelResidency) -> JSONObject {
        var model: JSONObject = ["installed": installed, "residency": residency.name]
        if let error = residency.error { model["error"] = error }
        return model
    }
}
