import Foundation
import VoiceToTextKit

/// What agents (and you, from a terminal) can do with VoiceToText. The CLI and `vtt help` read this list.
enum AgentCommands {
    static let all: [AgentCommand] = [
        AgentCommand(name: "status", summary: "What the app is doing, its settings, the model, and whether it has the mic and Accessibility.",
                     example: "vtt status --json") { _, services in
            services.dictation.reloadHistory()
            return services.agentStatus
        },
        AgentCommand(name: "start", summary: "Start recording the microphone. Returns once the mic is live: talk after that.",
                     example: "vtt start") { _, services in
            try await services.dictation.start()
            return ["state": services.dictation.state.name]
        },
        AgentCommand(name: "stop", summary: "Stop recording, transcribe, save to history, and print the text. --paste also pastes it into the front app.",
                     params: [.init(name: "paste", kind: .boolean, help: "also paste the text into the app in front")],
                     example: "vtt stop --json") { args, services in
            let dictation = services.dictation
            let text = try await dictation.stop(paste: try args.bool("paste") ?? false)
            var reply: JSONObject = ["text": text, "saved": !text.isEmpty, "inMemory": dictation.lastInMemory]
            // Key-up to text, in milliseconds: how fast it felt.
            if !text.isEmpty, let latency = dictation.lastLatency {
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
                     example: "vtt history list --limit 3 --json") { args, services in
            let limit = try args.int("limit", default: 10)
            guard limit > 0 else { throw AgentError.usage("--limit must be 1 or more") }
            services.dictation.reloadHistory()
            let history = services.dictation.history
            return ["entries": history.suffix(limit).reversed().map { ["date": $0.date, "text": $0.text] },
                    "total": history.count, "file": services.store.historyURL.path]
        },
        AgentCommand(name: "settings update", summary: "Change the model, the language, the sounds, or the microphone. Only the options you give change.",
                     params: [.init(name: "model", help: DictationSettings.models.joined(separator: ", ")),
                              .init(name: "language", help: "en, es, or auto to detect it"),
                              .init(name: "sounds", kind: .boolean, help: "Tink when the mic is live, Pop when it stops"),
                              .init(name: "microphone", help: "the microphone's name (or part of it) or UID, or system for the one macOS uses")],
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
                let code = language == "auto" ? "" : language
                guard DictationSettings.languages.contains(code) else { throw AgentError.usage("--language takes en, es, or auto") }
                settings.language = code
            }
            if let sounds = try args.bool("sounds") { settings.sounds = sounds }
            if let microphone = args.string("microphone") { settings.microphone = try Self.microphone(microphone, in: services.microphones) }
            services.dictation.settings = settings
            return ["model": settings.model, "language": settings.languageCode ?? "auto", "sounds": settings.sounds,
                    "input": services.inputStatus]
        },
    ]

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

    var agentStatus: JSONObject {
        let dictation = self.dictation
        // Live from the model when it exists; the fakes' value (the selected one's) otherwise.
        func model(_ variant: Parakeet.Variant) -> JSONObject {
            let residency = parakeet?.residency(of: variant.model)
                ?? (variant.model == dictation.settings.model ? permissions.residency : .off)
            var model: JSONObject = ["installed": variant.status.rawValue, "residency": residency.name]
            if let error = residency.error { model["error"] = error }
            return model
        }
        var status: JSONObject = [
            "state": dictation.state.name,
            // With the unseen one: "priming" while a held ⌥⌘ opens the mic before it fires.
            "phase": dictation.phaseName,
            // The commands that work right now. Anything else answers busy, not recording, or nothing to retry.
            "actions": Self.actions(dictation),
            "model": dictation.settings.model,
            "modelLoaded": parakeet?.loadedModel == dictation.settings.model,
            "models": Dictionary(uniqueKeysWithValues: Parakeet.Variant.allCases.map { ($0.model, model($0)) }),
            "language": dictation.settings.languageCode ?? "auto",
            "sounds": dictation.settings.sounds,
            "input": inputStatus,
            "microphone": permissions.microphone.rawValue,
            "accessibility": permissions.accessibility,
            "shortcut": hotkeys.combo.symbols,
            "shortcutRegistered": hotkeys.isRegistered,
            "history": dictation.history.count,
            "historyFile": store.historyURL.path,
            "canRetry": dictation.canRetry,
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
}
