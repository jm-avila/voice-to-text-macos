import Foundation

/// What people can change, saved as settings.json next to history.md.
public struct DictationSettings: Codable, Equatable, Sendable {
    public static let models = ["gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1", LocalWhisper.model, Parakeet.model, Parakeet.unifiedEnglish]
    /// ISO 639-1 codes offered in Settings. "" lets the model detect the language.
    public static let languages = ["", "en", "es", "ca", "fr", "de", "it", "pt"]

    public var model = Parakeet.model
    public var language = ""
    /// Tink when the mic is live, Pop when recording stops.
    public var sounds = true
    /// Starts and stops dictation from any app.
    public var shortcut = Shortcut.standard
    /// A click on the menu bar icon starts and stops dictation; right-click or ⌥-click opens the menu.
    public var clickToDictate = false
    /// The microphone's Core Audio UID. "" uses the one macOS uses (System Settings › Sound › Input).
    /// A chosen one that is not plugged in falls back to that.
    public var microphone = ""
    /// Voice command mode: a spoken phrase starts and stops dictation. Off unless turned on.
    public var voiceCommands = false
    public var voicePhrases = VoicePhrases.standard

    public init(model: String = Parakeet.model, language: String = "", sounds: Bool = true,
                shortcut: Shortcut = .standard, clickToDictate: Bool = false, microphone: String = "",
                voiceCommands: Bool = false, voicePhrases: VoicePhrases = .standard) {
        self.model = model
        self.language = language
        self.sounds = sounds
        self.shortcut = shortcut
        self.clickToDictate = clickToDictate
        self.microphone = microphone
        self.voiceCommands = voiceCommands
        self.voicePhrases = voicePhrases
    }

    /// The name in the Settings picker.
    public static func modelName(_ model: String) -> String {
        switch model {
        case LocalWhisper.model: "Whisper large-v3-turbo (on this Mac)"
        case Parakeet.model: "Parakeet Ultra (on this Mac, fastest)"
        case Parakeet.unifiedEnglish: "Parakeet Unified (on this Mac, English only)"
        default: "OpenAI \(model)"
        }
    }

    /// nil when the model should detect the language.
    public var languageCode: String? { language.isEmpty ? nil : language }

    private enum CodingKeys: String, CodingKey {
        case model, language, sounds, shortcut, clickToDictate, microphone, voiceCommands, voicePhrases
    }

    /// Missing keys keep their defaults, so an older file still loads.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? model
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? language
        sounds = try container.decodeIfPresent(Bool.self, forKey: .sounds) ?? sounds
        clickToDictate = try container.decodeIfPresent(Bool.self, forKey: .clickToDictate) ?? clickToDictate
        microphone = try container.decodeIfPresent(String.self, forKey: .microphone) ?? microphone
        voiceCommands = try container.decodeIfPresent(Bool.self, forKey: .voiceCommands) ?? voiceCommands
        // Phrases that can't be used (edited by hand) fall back to the standard ones, and so do the
        // standard ones of an older version: the person never changed them, so they get the new ones.
        if let saved = try? container.decodeIfPresent(VoicePhrases.self, forKey: .voicePhrases), saved.problem == nil,
           !VoicePhrases.earlierStandards.contains(saved) {
            voicePhrases = saved
        }
        // A bad shortcut (edited by hand) falls back to ⌃. instead of losing the other settings.
        if let saved = try? container.decodeIfPresent(Shortcut.self, forKey: .shortcut), saved.problem == nil {
            shortcut = saved
        }
    }

    public static func decode(_ data: Data?) -> DictationSettings {
        data.flatMap { try? JSONDecoder().decode(DictationSettings.self, from: $0) } ?? DictationSettings()
    }

    /// The standard phrases are not saved, so a later version's standard ones reach this person too.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(language, forKey: .language)
        try container.encode(sounds, forKey: .sounds)
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(clickToDictate, forKey: .clickToDictate)
        try container.encode(microphone, forKey: .microphone)
        try container.encode(voiceCommands, forKey: .voiceCommands)
        if voicePhrases != .standard { try container.encode(voicePhrases, forKey: .voicePhrases) }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
