import Foundation

/// What a spoken phrase asks for (voice command mode).
public enum VoiceCommand: String, Sendable, CaseIterable {
    case start, stop, cancel
}

/// The phrases that start, stop, and cancel a dictation by voice, saved in
/// settings.json. Several per command, so Spanish and English both work.
public struct VoicePhrases: Codable, Equatable, Sendable {
    public var start: [String]
    public var stop: [String]
    public var cancel: [String]

    /// Two words each, with "dictation"/"dictado": rare as a whole sentence, and
    /// rare at the end of one, so normal speech does not set them off.
    /// Apple's Spanish model often hears "empezar dictado" said at speed as "empezar el dictado"
    /// (measured through a real microphone), so each Spanish phrase also has its "el" form.
    public static let standard = VoicePhrases(start: ["start dictation", "empezar dictado", "empezar el dictado"],
                                              stop: ["stop dictation", "terminar dictado", "termina el dictado"],
                                              cancel: ["cancel dictation", "cancelar dictado", "cancelar el dictado"])

    /// What older versions saved as the standard phrases. Loaded, they become today's `standard`.
    static let earlierStandards = [
        VoicePhrases(start: ["start dictation", "empezar dictado"], stop: ["stop dictation", "terminar dictado"],
                     cancel: ["cancel dictation", "cancelar dictado"]),
        VoicePhrases(start: ["start dictation", "empezar dictado"], stop: ["stop dictation", "terminar dictado", "termina el dictado"],
                     cancel: ["cancel dictation", "cancelar dictado"]),
    ]

    public init(start: [String], stop: [String], cancel: [String]) {
        self.start = start
        self.stop = stop
        self.cancel = cancel
    }

    /// Missing keys keep their defaults, so an older file still loads.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decodeIfPresent([String].self, forKey: .start) ?? Self.standard.start
        stop = try container.decodeIfPresent([String].self, forKey: .stop) ?? Self.standard.stop
        cancel = try container.decodeIfPresent([String].self, forKey: .cancel) ?? Self.standard.cancel
    }

    public subscript(command: VoiceCommand) -> [String] {
        get {
            switch command {
            case .start: start
            case .stop: stop
            case .cancel: cancel
            }
        }
        set {
            switch command {
            case .start: start = newValue
            case .stop: stop = newValue
            case .cancel: cancel = newValue
            }
        }
    }

    /// "start dictation, empezar dictado" as typed in Settings: split at commas, tidied.
    public static func parse(_ list: String) -> [String] {
        var seen = Set<String>()
        return list.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline })
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !VoiceMatcher.words($0).isEmpty && seen.insert(VoiceMatcher.words($0).joined(separator: " ")).inserted }
    }

    public static func list(_ phrases: [String]) -> String { phrases.joined(separator: ", ") }

    /// Why these phrases can't be used, or nil. One word alone ("stop") is said
    /// all the time; cancel may be empty (no cancel by voice).
    public var problem: String? {
        for command in VoiceCommand.allCases {
            if command != .cancel, self[command].isEmpty { return "The \(command.rawValue) command needs a phrase." }
            for phrase in self[command] where VoiceMatcher.words(phrase).count < 2 {
                return "\u{201C}\(phrase)\u{201D} is one word. Use two or more, so normal speech does not set it off."
            }
        }
        var owner: [String: VoiceCommand] = [:]
        for command in VoiceCommand.allCases {
            for phrase in self[command] {
                let key = VoiceMatcher.words(phrase).joined(separator: " ")
                if let other = owner[key], other != command {
                    return "\u{201C}\(phrase)\u{201D} is both the \(other.rawValue) and the \(command.rawValue) phrase."
                }
                owner[key] = command
            }
        }
        return nil
    }
}

/// Finds a command in what the listener heard, and takes the stop phrase out of a transcript.
/// Case, accents, and punctuation never matter: "¡Terminar dictado!" is "terminar dictado".
public enum VoiceMatcher {
    public struct Match: Equatable, Sendable {
        public var command: VoiceCommand
        /// The phrase from the settings that matched.
        public var phrase: String
    }

    /// How alike two phrases must be (1 is the same letters) to count as heard:
    /// "star dictation" passes, "start dictating" does not.
    public static let alike = 0.9
    /// For taking the stop phrase out of the final text, when the listener already
    /// heard it: the other model may spell it differently.
    static let alikeInTranscript = 0.7

    /// The words of a text: lowercase, no accents, no punctuation.
    public static func words(_ text: String) -> [String] {
        tokens(text).map(\.word)
    }

    /// The command in what was heard.
    /// Idle (`whole`): the utterance must be the phrase and nothing else, so
    /// "I told him to start dictation tomorrow" starts nothing.
    /// While recording: the utterance ends with the stop or cancel phrase.
    public static func command(in heard: String, whole: Bool, phrases: VoicePhrases) -> Match? {
        let heard = words(heard)
        guard !heard.isEmpty else { return nil }
        var best: (match: Match, score: Double)?
        for command in VoiceCommand.allCases where whole || command != .start {
            for phrase in phrases[command] {
                let wanted = words(phrase)
                guard !wanted.isEmpty, heard.count >= wanted.count else { continue }
                // Whole: the same number of words (one more or fewer would be another sentence).
                guard !whole || heard.count == wanted.count else { continue }
                let score = similarity(heard.suffix(wanted.count).joined(separator: " "), wanted.joined(separator: " "))
                if score >= alike, score > best?.score ?? 0 { best = (Match(command: command, phrase: phrase), score) }
            }
        }
        return best?.match
    }

    /// The transcript without the stop phrase and anything after it. The phrase is
    /// looked for at the end (the listener heard it there): the same words first,
    /// then words that only sound alike. Text with no phrase comes back as it is.
    public static func trim(_ text: String, stop phrases: [String]) -> String {
        let tokens = tokens(text)
        guard !tokens.isEmpty else { return text }
        var cut: Int?
        // The same words, the last time they were said within the last few words.
        for phrase in phrases {
            let wanted = words(phrase)
            guard !wanted.isEmpty, tokens.count >= wanted.count else { continue }
            let earliest = max(0, tokens.count - wanted.count - tailWords)
            for start in stride(from: tokens.count - wanted.count, through: earliest, by: -1)
            where tokens[start ..< start + wanted.count].map(\.word) == wanted {
                // The latest one: a phrase said earlier in the other language is dictated text.
                if start > cut ?? -1 { cut = start }
                break
            }
        }
        // Spelled another way by the dictation model: the last words, if they are close enough.
        if cut == nil {
            var best = alikeInTranscript
            for phrase in phrases {
                let wanted = words(phrase)
                for count in [wanted.count, wanted.count + 1, wanted.count - 1] where count >= 1 && count <= tokens.count {
                    let tail = tokens.suffix(count).map(\.word)
                    // Both ends must sound like the phrase's: "the dictation" is not "stop dictation".
                    guard let first = wanted.first, let last = wanted.last, similarity(tail[0], first) >= 0.6,
                          similarity(tail[tail.count - 1], last) >= 0.6 else { continue }
                    let score = similarity(tail.joined(separator: " "), wanted.joined(separator: " "))
                    if score >= best { best = score; cut = tokens.count - count }
                }
            }
        }
        guard let cut else { return text }
        let kept = text[..<tokens[cut].range.lowerBound]
        // "See you tomorrow, " keeps no comma; "¿" or "(" opened for the phrase goes too.
        let loose = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:-–—¿¡([\"“'"))
        return String(kept).trimmingCharacters(in: .whitespacesAndNewlines).trimmingSuffix(in: loose)
    }

    /// How far before the end a stop phrase may be and still be the command (words after it are dropped).
    static let tailWords = 6

    /// 1 for the same text, 0 for nothing in common (Levenshtein distance over the longer length).
    public static func similarity(_ a: String, _ b: String) -> Double {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }
        var previous = Array(0 ... b.count)
        for (i, left) in a.enumerated() {
            var current = [i + 1] + [Int](repeating: 0, count: b.count)
            for (j, right) in b.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (left == right ? 0 : 1))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    /// Each word with where it is in the text.
    private static func tokens(_ text: String) -> [(word: String, range: Range<String.Index>)] {
        var tokens: [(word: String, range: Range<String.Index>)] = []
        var start: String.Index?
        func close(at end: String.Index) {
            guard let from = start else { return }
            let word = text[from ..< end].folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            tokens.append((word, from ..< end))
            start = nil
        }
        for index in text.indices {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else {
                close(at: index)
            }
        }
        close(at: text.endIndex)
        return tokens
    }
}

private extension String {
    func trimmingSuffix(in set: CharacterSet) -> String {
        var scalars = unicodeScalars
        while let last = scalars.last, set.contains(last) { scalars.removeLast() }
        return String(scalars)
    }
}

/// Which of the system's speech locales the listener uses: the dictation
/// language, then the Mac's own languages, then English, two at most. A command
/// is checked in each, so Spanish and English phrases both work.
public enum VoiceLocales {
    public static let limit = 2

    /// `language` is the setting ("es", or nil to detect). `preferred` are the Mac's
    /// languages ("es-ES", "en-US"), `supported` what the system can recognize (BCP 47).
    public static func pick(language: String?, preferred: [String], supported: [String]) -> [String] {
        var picked: [String] = []
        func add(_ wanted: String) {
            guard picked.count < limit, let locale = match(wanted, preferred: preferred, supported: supported),
                  !picked.contains(where: { code($0) == code(locale) }) else { return }
            picked.append(locale)
        }
        if let language { add(language) }
        preferred.forEach(add)
        add("en")
        return picked
    }

    /// The supported locale for a language or locale: the same one, else the Mac's
    /// region for that language, else the language's own country (es-ES, en-US), else any.
    static func match(_ wanted: String, preferred: [String], supported: [String]) -> String? {
        let wanted = wanted.replacingOccurrences(of: "_", with: "-")
        if let same = supported.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) { return same }
        let language = code(wanted)
        let candidates = supported.filter { code($0) == language }
        let regional = preferred.map { $0.replacingOccurrences(of: "_", with: "-") }.filter { code($0) == language }
        for locale in regional {
            if let same = candidates.first(where: { $0.caseInsensitiveCompare(locale) == .orderedSame }) { return same }
        }
        let home = ["en": "en-US", "es": "es-ES", "fr": "fr-FR", "de": "de-DE", "it": "it-IT", "pt": "pt-PT"][language]
        return candidates.first { $0 == home } ?? candidates.first
    }

    static func code(_ locale: String) -> String {
        String(locale.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }
}
