import Foundation

/// What people can change, saved as settings.json next to history.md.
public struct DictationSettings: Codable, Equatable, Sendable {
    public static let models = Parakeet.models
    /// "" lets the model detect the language.
    public static let languages = ["", "en", "es"]

    public var model = Parakeet.model
    public var language = ""
    /// Tink when the mic is live, Pop when recording stops.
    public var sounds = true
    public var shortcut = Shortcut.standard
    /// The microphone's Core Audio UID. "" uses the system's input; an unplugged one falls back to it.
    public var microphone = ""

    public init(model: String = Parakeet.model, language: String = "", sounds: Bool = true,
                shortcut: Shortcut = .standard, microphone: String = "") {
        self.model = model
        self.language = language
        self.sounds = sounds
        self.shortcut = shortcut
        self.microphone = microphone
    }

    public static func modelName(_ model: String) -> String {
        model == Parakeet.unifiedEnglish ? "Parakeet Unified (English only)" : "Parakeet Ultra (English, Spanish, …)"
    }

    /// nil when the model should detect the language.
    public var languageCode: String? { language.isEmpty ? nil : language }

    private enum CodingKeys: String, CodingKey { case model, language, sounds, shortcut, microphone }

    /// Missing keys keep their defaults; a model or language this version no longer
    /// offers (OpenAI, Whisper, French…) falls back to the default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let model = try? container.decode(String.self, forKey: .model), Self.models.contains(model) { self.model = model }
        if let language = try? container.decode(String.self, forKey: .language), Self.languages.contains(language) {
            self.language = language
        }
        sounds = (try? container.decode(Bool.self, forKey: .sounds)) ?? sounds
        microphone = (try? container.decode(String.self, forKey: .microphone)) ?? microphone
        // A bad shortcut (edited by hand) falls back to the standard one instead of losing the rest.
        if let saved = try? container.decode(Shortcut.self, forKey: .shortcut), saved.problem == nil { shortcut = saved }
    }

    public static func decode(_ data: Data?) -> DictationSettings {
        data.flatMap { try? JSONDecoder().decode(DictationSettings.self, from: $0) } ?? DictationSettings()
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
