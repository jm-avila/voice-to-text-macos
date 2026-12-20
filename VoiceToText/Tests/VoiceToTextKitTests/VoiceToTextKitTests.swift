import Foundation
import Testing
@testable import VoiceToTextKit

@Suite("S-004 The transcript is one clean line")
struct CleanTranscript {
    @Test("Line breaks become single spaces and the ends are trimmed", arguments: [
        ("Hello world", "Hello world"),
        ("  Hello world \n", "Hello world"),
        ("First line.\nSecond line.", "First line. Second line."),
        ("Para one.\n\nPara two.\r\nThree.", "Para one. Para two. Three."),
        ("\n \n", ""),
        ("", ""),
    ])
    func clean(raw: String, expected: String) {
        #expect(Transcript.clean(raw) == expected)
    }
}

@Suite("S-002 The HUD shows time and level")
struct HUDNumbers {
    @Test("Elapsed time reads like a clock", arguments: [
        (0.0, "0:00"), (7.9, "0:07"), (65, "1:05"), (754, "12:34"), (3723, "1:02:03"), (-3, "0:00"),
    ])
    func elapsed(seconds: Double, expected: String) {
        #expect(Elapsed.text(seconds) == expected)
    }

    @Test("The meter maps -50 to 0 dB onto 0 to 1, and clamps", arguments: [
        (Float(-160), Float(0)), (-50, 0), (-25, 0.5), (0, 1), (6, 1), (-.infinity, 0), (.nan, 0),
    ])
    func meter(decibels: Float, expected: Float) {
        #expect(Meter.level(decibels: decibels) == expected)
    }
}

@Suite("S-005 History is the bash tool's history.md")
struct History {
    let utc = TimeZone(identifier: "UTC")!

    @Test("An entry is a timestamp header, a blank line, the text, and a blank line")
    func entryFormat() {
        let date = Date(timeIntervalSince1970: 1_790_514_888)   // 2026-09-27 13:14:48 UTC
        #expect(HistoryLog.entry("Hello, this is a test.", at: date, timeZone: utc)
                == "## 2026-09-27 13:14:48\n\nHello, this is a test.\n\n")
    }

    @Test("A file the bash tool wrote reads back entry by entry, oldest first")
    func parseBashFile() {
        let file = """
        ## 2026-09-27 13:14:48

        Hello, this is a test of the voice-to-text tool.

        ## 2026-09-28 09:00:01

        Hola, esto es una prueba.

        """
        #expect(HistoryLog.parse(file) == [
            HistoryEntry(date: "2026-09-27 13:14:48", text: "Hello, this is a test of the voice-to-text tool."),
            HistoryEntry(date: "2026-09-28 09:00:01", text: "Hola, esto es una prueba."),
        ])
    }

    @Test("Writing then reading gives the same entries")
    func roundTrip() {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let file = HistoryLog.entry("one", at: first, timeZone: utc) + HistoryLog.entry("two", at: first + 61, timeZone: utc)
        #expect(HistoryLog.parse(file).map(\.text) == ["one", "two"])
        #expect(HistoryLog.parse(file).last?.date == HistoryLog.stamp(first + 61, timeZone: utc))
    }

    @Test("Text before the first header, and an empty file, give no entries")
    func noEntries() {
        #expect(HistoryLog.parse("").isEmpty)
        #expect(HistoryLog.parse("# My notes\n\nsome text\n").isEmpty)
    }
}

@Suite("S-007 Settings")
struct Settings {
    @Test("Settings survive a save and a load")
    func roundTrip() throws {
        let settings = DictationSettings(model: Parakeet.unifiedEnglish, language: "es", sounds: false, microphone: "BuiltInMicrophoneDevice")
        #expect(DictationSettings.decode(try settings.encoded()) == settings)
        #expect(settings.languageCode == "es")
        #expect(DictationSettings().languageCode == nil)
        #expect(DictationSettings().model == Parakeet.model)
    }

    @Test("Missing keys keep their defaults; removed models and languages, and a broken file, give the defaults")
    func lenient() {
        #expect(DictationSettings.decode(Data(#"{"language":"es"}"#.utf8)) == DictationSettings(language: "es"))
        // An older version's file: OpenAI or Whisper, French, click to dictate, voice commands.
        let old = DictationSettings.decode(Data(#"{"model":"whisper-1","language":"fr","sounds":false,"clickToDictate":true,"voiceCommands":true}"#.utf8))
        #expect(old == DictationSettings(sounds: false))
        #expect(DictationSettings.decode(Data("not json".utf8)) == DictationSettings())
        #expect(DictationSettings.decode(nil) == DictationSettings())
    }

    @Test("Settings offers both Parakeet models and three languages")
    func offered() {
        #expect(DictationSettings.models == [Parakeet.model, Parakeet.unifiedEnglish])
        #expect(DictationSettings.modelName(Parakeet.unifiedEnglish).contains("English only"))
        #expect(DictationSettings.languages == ["", "en", "es"])
    }
}

@Suite("S-011 Change the shortcut")
struct ChangeShortcut {
    @Test("The default is ⌃.")
    func standard() {
        #expect(DictationSettings().shortcut == .standard)
        #expect(Shortcut.standard.symbols == "⌃.")
        #expect(Shortcut.standard.problem == nil)
    }

    @Test("Modifiers read in Apple's order")
    func symbols() {
        let all = Shortcut(keyCode: 2, modifiers: Shortcut.command | Shortcut.shift | Shortcut.option | Shortcut.control, key: "D")
        #expect(all.symbols == "⌃⌥⇧⌘D")
        #expect(Shortcut(keyCode: 49, modifiers: Shortcut.option, key: "Space").symbols == "⌥Space")
    }

    @Test("Other bits (caps lock, the mouse button) are dropped")
    func strayBits() {
        #expect(Shortcut(keyCode: 2, modifiers: Shortcut.option | 0x0400 | 0x0080, key: "D").modifiers == Shortcut.option)
    }

    @Test("A key needs ⌃ or ⌥: ⇧ or ⌘ alone would take keys from every app", arguments: [
        (UInt32(0), false), (Shortcut.shift, false), (Shortcut.command, false), (Shortcut.command | Shortcut.shift, false),
        (Shortcut.control, true), (Shortcut.option | Shortcut.shift, true), (Shortcut.command | Shortcut.option, true),
    ])
    func needsModifier(modifiers: UInt32, ok: Bool) {
        #expect((Shortcut(keyCode: 2, modifiers: modifiers, key: "D").problem == nil) == ok)
    }

    @Test("A key with no name is refused")
    func noName() {
        #expect(Shortcut(keyCode: 2, modifiers: Shortcut.control, key: "").problem != nil)
    }

    @Test("The shortcut is saved, and an old or broken one gives ⌃.")
    func saved() throws {
        let custom = DictationSettings(shortcut: Shortcut(keyCode: 2, modifiers: Shortcut.option | Shortcut.command, key: "D"))
        #expect(DictationSettings.decode(try custom.encoded()) == custom)
        #expect(DictationSettings.decode(Data(#"{"sounds":false}"#.utf8)).shortcut == .standard)
        let shiftOnly = #"{"language":"es","shortcut":{"keyCode":2,"modifiers":512,"key":"D"}}"#
        #expect(DictationSettings.decode(Data(shiftOnly.utf8)) == DictationSettings(language: "es"))
        let capsLock = #"{"shortcut":{"keyCode":2,"modifiers":5120,"key":"D"}}"#   // ⌃ + caps lock
        #expect(DictationSettings.decode(Data(capsLock.utf8)).shortcut.modifiers == Shortcut.control)
        let wrongType = #"{"language":"es","shortcut":"ctrl+d"}"#
        #expect(DictationSettings.decode(Data(wrongType.utf8)) == DictationSettings(language: "es"))
    }

    @Test("Modifiers alone: two of them, with ⌃ or ⌥, shown with no key, saved")
    func modifiersOnly() throws {
        let optionCommand = Shortcut.modifiersOnly(Shortcut.option | Shortcut.command)
        #expect(optionCommand.isModifiersOnly && optionCommand.symbols == "⌥⌘" && optionCommand.problem == nil)
        #expect(!Shortcut.standard.isModifiersOnly)
        #expect(Shortcut.modifiersOnly(Shortcut.option).problem != nil)
        #expect(Shortcut.modifiersOnly(Shortcut.command | Shortcut.shift).problem != nil)
        let saved = DictationSettings(shortcut: optionCommand)
        #expect(DictationSettings.decode(try saved.encoded()).shortcut == optionCommand)
    }

    static let optionCommand = Shortcut.option | Shortcut.command

    /// Feeds a ⌥⌘ tap the held modifiers in turn (nil: a key or click) and gives the indexes where it fired.
    static func fires(_ steps: [UInt32?]) -> [Int] {
        events(steps).filter { $0.event == .released }.map(\.index)
    }

    static func events(_ steps: [UInt32?]) -> [(index: Int, event: ModifierTap.Event)] {
        var tap = ModifierTap(optionCommand)
        return steps.indices.compactMap { index in
            let event = steps[index].map { tap.changed(to: $0) } ?? tap.otherInput()
            return event.map { (index, $0) }
        }
    }

    @Test("A ⌥⌘ press says pressed at once, then released for a tap or spoiled for ⌥⌘I, once each")
    func tapEvents() {
        let tap = Self.events([Shortcut.option, Self.optionCommand, Shortcut.command, 0])
        #expect(tap.map(\.index) == [1, 3] && tap.map(\.event) == [.pressed, .released])
        let key = Self.events([Self.optionCommand, nil, nil, Self.optionCommand | Shortcut.shift, 0])
        #expect(key.map(\.index) == [0, 1] && key.map(\.event) == [.pressed, .spoiled])
        // A key before both are held: never pressed, so nothing to drop.
        #expect(Self.events([Shortcut.option, nil, Self.optionCommand, 0]).isEmpty)
    }

    @Test("A ⌥⌘ tap fires when both are let go, in any order")
    func tapFires() {
        #expect(Self.fires([Shortcut.option, Self.optionCommand, Shortcut.command, 0,
                            Shortcut.command, Self.optionCommand, Shortcut.option, 0]) == [3, 7])
    }

    @Test("A key, a click, or an extra modifier while held spoils the tap; the next one works")
    func tapSpoiled() {
        #expect(Self.fires([Self.optionCommand, nil, 0,   // ⌥⌘I
                            Self.optionCommand, Self.optionCommand | Shortcut.shift, Self.optionCommand, 0,
                            nil,   // typing with nothing held spoils nothing
                            Self.optionCommand, 0]) == [9])
    }

    @Test("Only one of the two, or a key first, never fires")
    func tapPartial() {
        #expect(Self.fires([Shortcut.option, 0, Shortcut.option, nil, Self.optionCommand, 0]) == [])
    }
}
