import Foundation
import Testing
@testable import VoiceToTextKit

/// S-020 Voice command mode: what counts as a command, and what is left of the text.
@Suite struct VoiceCommandTests {
    let phrases = VoicePhrases.standard

    private func heard(_ text: String, whole: Bool) -> VoiceCommand? {
        VoiceMatcher.command(in: text, whole: whole, phrases: phrases)?.command
    }

    @Test func wordsIgnoreCaseAccentsAndPunctuation() {
        #expect(VoiceMatcher.words("¡Terminar  Dictádo!") == ["terminar", "dictado"])
        #expect(VoiceMatcher.words("Stop, dictation.") == ["stop", "dictation"])
        #expect(VoiceMatcher.words(" … ") == [])
    }

    @Test func idleACommandIsTheWholeUtterance() {
        #expect(heard("Start dictation.", whole: true) == .start)
        #expect(heard("Empezar dictado", whole: true) == .start)
        #expect(VoiceMatcher.command(in: "¡Empezar dictado!", whole: true, phrases: phrases)?.phrase == "empezar dictado")
        // Normal speech that has the words in it starts nothing.
        #expect(heard("I told him to start dictation tomorrow", whole: true) == nil)
        #expect(heard("Please start dictation", whole: true) == nil)
        #expect(heard("Start dictation now", whole: true) == nil)
        #expect(heard("start", whole: true) == nil)
        #expect(heard("dictation", whole: true) == nil)
        #expect(heard("", whole: true) == nil)
    }

    @Test func idleAlsoHearsStopAndCancelSoTheTableDecides() {
        #expect(heard("Cancel dictation.", whole: true) == .cancel)
        #expect(heard("Stop dictation", whole: true) == .stop)
    }

    @Test func aSlipOfTheRecognizerStillCounts() {
        #expect(heard("Star dictation", whole: true) == .start)
        #expect(heard("Empezar dictados", whole: true) == .start)
        // Another word is another sentence.
        #expect(heard("Start dictating", whole: true) == nil)
        #expect(heard("Smart vacation", whole: true) == nil)
        #expect(heard("Stop the station", whole: true) == nil)
    }

    @Test func whileRecordingTheUtteranceEndsWithStopOrCancel() {
        #expect(heard("Move our sync to Thursday at 4. Stop dictation.", whole: false) == .stop)
        #expect(heard("mueve la reunión al jueves, terminar dictado", whole: false) == .stop)
        // How Apple's Spanish model hears the phrases said at speed through a real microphone.
        #expect(heard("Empezar el dictado", whole: true) == .start)
        #expect(heard("Esto no vale, cancelar el dictado.", whole: false) == .cancel)
        #expect(heard("Envía el informe al equipo antes del viernes termina el dictado.", whole: false) == .stop)
        #expect(VoiceMatcher.trim("Envía el informe al equipo antes del viernes, termina el dictado.", stop: phrases.stop) == "Envía el informe al equipo antes del viernes")
        #expect(heard("Stop dictation", whole: false) == .stop)
        #expect(heard("no, forget it. Cancelar dictado.", whole: false) == .cancel)
        // In the middle of a sentence it is only words; start does nothing while recording.
        #expect(heard("stop dictation is what I say at the end", whole: false) == nil)
        #expect(heard("and then you start dictation", whole: false) == nil)
        #expect(heard("we should stop", whole: false) == nil)
    }

    @Test func trimTakesTheStopPhraseAndWhatFollowsOut() {
        let stop = phrases.stop
        #expect(VoiceMatcher.trim("Move our sync to Thursday at 4. Stop dictation.", stop: stop) == "Move our sync to Thursday at 4.")
        #expect(VoiceMatcher.trim("See you tomorrow, stop dictation", stop: stop) == "See you tomorrow")
        #expect(VoiceMatcher.trim("Mueve la reunión al jueves. ¡Terminar dictado!", stop: stop) == "Mueve la reunión al jueves.")
        #expect(VoiceMatcher.trim("Mueve la reunión al jueves. Terminar dictado. Gracias.", stop: stop) == "Mueve la reunión al jueves.")
        #expect(VoiceMatcher.trim("Stop dictation.", stop: stop) == "")
        #expect(VoiceMatcher.trim("  stop   DICTATION  ", stop: stop) == "")
    }

    @Test func trimKeepsTextWithNoPhraseAndThePhraseSaidLongBefore() {
        let stop = phrases.stop
        #expect(VoiceMatcher.trim("Nothing to cut here.", stop: stop) == "Nothing to cut here.")
        #expect(VoiceMatcher.trim("", stop: stop) == "")
        #expect(VoiceMatcher.trim("Hello.", stop: []) == "Hello.")
        // Dictated on purpose early on, then stopped by voice: only the last one goes.
        let text = "To finish you say stop dictation and it pastes what you said before that, all of it. Stop dictation."
        #expect(VoiceMatcher.trim(text, stop: stop) == "To finish you say stop dictation and it pastes what you said before that, all of it.")
    }

    @Test func trimCutsAtTheLastStopPhraseNotAnEarlierOneInTheOtherLanguage() {
        let stop = phrases.stop
        #expect(VoiceMatcher.trim("Decimos terminar dictado y luego stop dictation", stop: stop) == "Decimos terminar dictado y luego")
    }

    @Test func trimFindsThePhraseTheDictationModelSpelledAnotherWay() {
        let stop = phrases.stop
        #expect(VoiceMatcher.trim("Send it today. Stop dictations.", stop: stop) == "Send it today.")
        #expect(VoiceMatcher.trim("Send it today. Stop the dictation.", stop: stop) == "Send it today.")
        #expect(VoiceMatcher.trim("Envíalo hoy. Termina el dictado.", stop: stop) == "Envíalo hoy.")
        // Not alike: nothing is cut.
        #expect(VoiceMatcher.trim("Send it today. Thanks a lot.", stop: stop) == "Send it today. Thanks a lot.")
    }

    @Test func phrasesParseFromACommaList() {
        #expect(VoicePhrases.parse(" start  dictation , Empezar dictado,, ") == ["start dictation", "Empezar dictado"])
        #expect(VoicePhrases.parse("uno dos; tres cuatro\ncinco seis") == ["uno dos", "tres cuatro", "cinco seis"])
        #expect(VoicePhrases.parse("Start dictation, start DICTATION!") == ["Start dictation"])
        #expect(VoicePhrases.parse(" , ") == [])
        #expect(VoicePhrases.list(["a b", "c d"]) == "a b, c d")
    }

    @Test func phrasesThatWouldMisfireAreRefused() {
        #expect(VoicePhrases.standard.problem == nil)
        var phrases = VoicePhrases.standard
        phrases.stop = ["stop"]
        #expect(phrases.problem?.contains("one word") == true)
        phrases.stop = []
        #expect(phrases.problem?.contains("stop command needs") == true)
        phrases = .standard
        phrases.cancel = []
        #expect(phrases.problem == nil)
        phrases.cancel = ["Stop Dictation!"]
        #expect(phrases.problem?.contains("both") == true)
    }

    @Test func settingsKeepVoiceOffByDefaultAndSurviveAnOldOrBadFile() throws {
        #expect(DictationSettings().voiceCommands == false)
        #expect(DictationSettings.decode(Data(#"{"model":"whisper-1"}"#.utf8)).voicePhrases == .standard)
        var settings = DictationSettings()
        settings.voiceCommands = true
        settings.voicePhrases.start = ["hola dictado"]
        let loaded = DictationSettings.decode(try settings.encoded())
        #expect(loaded.voiceCommands && loaded.voicePhrases.start == ["hola dictado"])
        // Edited by hand into something that would misfire: the standard phrases, the rest kept.
        let bad = DictationSettings.decode(Data(#"{"voiceCommands":true,"voicePhrases":{"start":["go"],"stop":["stop dictation"],"cancel":[]}}"#.utf8))
        #expect(bad.voiceCommands && bad.voicePhrases == .standard)
        let partial = DictationSettings.decode(Data(#"{"voicePhrases":{"stop":["fin del dictado"]}}"#.utf8))
        #expect(partial.voicePhrases.stop == ["fin del dictado"] && partial.voicePhrases.start == VoicePhrases.standard.start)
    }

    @Test func localesAreTheDictationLanguageThenTheMacsThenEnglish() {
        let supported = ["de-DE", "en-GB", "en-US", "es-ES", "es-MX", "es-US", "fr-FR", "pt-BR", "pt-PT"]
        #expect(VoiceLocales.pick(language: "es", preferred: ["en-US"], supported: supported) == ["es-ES", "en-US"])
        #expect(VoiceLocales.pick(language: "es", preferred: ["es-MX", "en-GB"], supported: supported) == ["es-MX", "en-GB"])
        #expect(VoiceLocales.pick(language: nil, preferred: ["es-ES", "en-US", "fr-FR"], supported: supported) == ["es-ES", "en-US"])
        #expect(VoiceLocales.pick(language: nil, preferred: ["en-US"], supported: supported) == ["en-US"])
        #expect(VoiceLocales.pick(language: "en", preferred: ["es-ES"], supported: supported) == ["en-US", "es-ES"])
        // Catalan has no speech model: the Mac's languages, then English.
        #expect(VoiceLocales.pick(language: "ca", preferred: ["ca-ES", "es-ES"], supported: supported) == ["es-ES", "en-US"])
        #expect(VoiceLocales.pick(language: "pt", preferred: [], supported: supported) == ["pt-PT", "en-US"])
        #expect(VoiceLocales.pick(language: nil, preferred: ["ja-JP"], supported: []) == [])
    }
}

/// S-020 The listener only wakes the recognizer for something said and then a pause.
@Suite struct UtteranceDetectorTests {
    static func tone(_ seconds: Double, level: Float = 0.2) -> [Float] {
        (0 ..< Int(seconds * Double(WAV.rate))).map { level * sin(Float($0) * 2 * .pi * 200 / Float(WAV.rate)) }
    }

    static func quiet(_ seconds: Double, level: Float = 0) -> [Float] {
        (0 ..< Int(seconds * Double(WAV.rate))).map { level * sin(Float($0) * 2 * .pi * 90 / Float(WAV.rate)) }
    }

    /// Fed 100 ms at a time, like the microphone.
    static func feed(_ detector: inout UtteranceDetector, _ samples: [Float]) -> [Utterance] {
        var found: [Utterance] = []
        for start in stride(from: 0, to: samples.count, by: 1_600) {
            found += detector.append(Array(samples[start ..< min(start + 1_600, samples.count)]))
        }
        return found
    }

    @Test func somethingSaidThenAPauseIsOneUtterance() {
        var detector = UtteranceDetector()
        let found = Self.feed(&detector, Self.quiet(0.5) + Self.tone(1.2) + Self.quiet(1))
        #expect(found.count == 1)
        #expect(abs((found.first?.seconds ?? 0) - 1.2) < 0.1)
        #expect(found.first?.isWhole == true)
        // The speech with a little quiet on both sides.
        let length = Double(found.first?.samples.count ?? 0) / Double(WAV.rate)
        #expect(length > 1.3 && length < 1.8)
    }

    @Test func silenceAndAClickAreNothing() {
        var detector = UtteranceDetector()
        #expect(Self.feed(&detector, Self.quiet(3)).isEmpty)
        #expect(Self.feed(&detector, Self.quiet(1) + Self.tone(0.04) + Self.quiet(1.5)).isEmpty)
    }

    @Test func nothingIsFoundUntilThePause() {
        var detector = UtteranceDetector()
        #expect(Self.feed(&detector, Self.quiet(0.3) + Self.tone(1) + Self.quiet(0.3)).isEmpty)
        // A breath between words is not the end.
        #expect(Self.feed(&detector, Self.tone(0.6) + Self.quiet(0.2)).isEmpty)
        #expect(Self.feed(&detector, Self.quiet(0.6)).count == 1)
    }

    @Test func aLongStretchGivesOnlyItsLastSeconds() {
        var detector = UtteranceDetector()
        let found = Self.feed(&detector, Self.quiet(0.4) + Self.tone(9) + Self.quiet(1))
        #expect(found.count == 1)
        #expect(found.first?.isWhole == false)
        #expect(abs((found.first?.seconds ?? 0) - 9) < 0.1)
        let length = Double(found.first?.samples.count ?? 0) / Double(WAV.rate)
        #expect(length > 3.9 && length < 4.3)
    }

    @Test func speechOverTheRoomsNoiseIsFoundAndTheNoiseAloneIsNot() {
        var detector = UtteranceDetector()
        let room: Float = 0.004
        #expect(Self.feed(&detector, Self.quiet(4, level: room)).isEmpty)
        let found = Self.feed(&detector, Self.tone(1, level: 0.1) + Self.quiet(1, level: room))
        #expect(found.count == 1)
    }

    @Test func twoUtterancesComeOneByOneAndResetForgets() {
        var detector = UtteranceDetector()
        let found = Self.feed(&detector, Self.tone(0.8) + Self.quiet(0.8) + Self.tone(0.5) + Self.quiet(0.8))
        #expect(found.count == 2)
        _ = Self.feed(&detector, Self.tone(1))
        detector.reset()
        #expect(Self.feed(&detector, Self.quiet(1)).isEmpty)
    }

    @Test func digitalSilenceDoesNotMakeTheRoomSpeech() {
        var detector = UtteranceDetector()
        let room: Float = 0.004
        // Exact zeros (a muted input, a device switch) used to pin the noise at zero.
        _ = Self.feed(&detector, Self.quiet(1))
        #expect(Self.feed(&detector, Self.quiet(15, level: room)).isEmpty)
        let found = Self.feed(&detector, Self.tone(1, level: 0.1) + Self.quiet(1, level: room))
        #expect(found.count == 1 && found.first?.isWhole == true)
    }

    @Test func hoursOfAudioKeepOnlyTheLastSeconds() {
        var detector = UtteranceDetector()
        for _ in 0 ..< 200 { _ = detector.append(Self.quiet(1, level: 0.001)) }
        let found = Self.feed(&detector, Self.tone(1) + Self.quiet(1))
        #expect(found.count == 1 && found.first?.isWhole == true)
    }
}
