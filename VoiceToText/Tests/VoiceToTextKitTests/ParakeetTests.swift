import FluidAudio
import Foundation
import Testing
@testable import VoiceToTextKit

@Suite("Parakeet")
struct ParakeetTests {
    @Test("The language is only a script hint; none or an unknown code is no hint")
    func hint() {
        #expect(Parakeet.hint("es")?.rawValue == "es")
        #expect(Parakeet.hint(nil) == nil)
        #expect(Parakeet.hint("xx") == nil)
    }

    @Test("Each id maps to its model and back; anything else is none")
    func variants() {
        for variant in Parakeet.Variant.allCases { #expect(Parakeet.Variant(model: variant.model) == variant) }
        #expect(Parakeet.Variant(model: "gpt-4o-transcribe") == nil)
        #expect(Parakeet.Variant.unifiedEnglish.directory.lastPathComponent == "parakeet-unified-en-0.6b")
    }

    @Test("Nothing loaded: every residency is off; an unknown id, an empty file, or under a quarter second loads nothing")
    func nothingLoaded() async throws {
        let parakeet = ParakeetTranscriber()
        await #expect(throws: TranscriptionError.self) { try await parakeet.load("whisper-1") }
        let file = FileManager.default.temporaryDirectory.appending(path: "vtt-parakeet-\(UUID()).m4a")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: TranscriptionError.emptyRecording) {
            try await parakeet.transcribe(file, model: Parakeet.model, language: "es")
        }
        #expect(try await parakeet.transcribe(samples: [Float](repeating: 0.1, count: 3_000), model: Parakeet.model, language: "es") == "")
        #expect(parakeet.loadedModel == nil)
        #expect(Parakeet.models.allSatisfy { parakeet.residency(of: $0) == .off })
    }

    @Test("The buffer keeps samples in order from any thread, empties when taken, and lets go of all past its limit")
    func buffer() async {
        let buffer = SampleBuffer()
        buffer.append([1, 2])
        await Task.detached { buffer.append([3]) }.value
        #expect(buffer.take() == [1, 2, 3])
        #expect(buffer.take().isEmpty)
        let small = SampleBuffer(limit: 4)
        small.append([1, 2, 3])
        small.append([4, 5])
        small.append([6])
        #expect(small.take().isEmpty)
    }

    /// The real model, when it is downloaded (pick it once in Settings). `say` makes the speech.
    @Test("Ultra: Spanish and English come back in their own language, from a file or memory",
          .enabled(if: Parakeet.Variant.ultra.status == .ready))
    func realUltra() async throws {
        let parakeet = ParakeetTranscriber()
        try await parakeet.load(Parakeet.model)   // what picking it in Settings does
        #expect(parakeet.residency(of: Parakeet.model) == .ready)
        for (voice, text) in [
            // Not Mónica: through Process the accented name picks a voice that is not Spanish.
            ("Paulina", "Hola, esto es una prueba de dictado."),
            // English with Español chosen stays English.
            ("Samantha", "This is a quick dictation test."),
            ("Paulina", "Sí, claro."),
        ] {
            let file = try Self.say(voice, text)
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(try await parakeet.transcribe(file, model: Parakeet.model, language: "es") == text)
            let samples = try AudioConverter().resampleAudioFile(path: file.path)
            #expect(try await parakeet.transcribe(samples: samples, model: Parakeet.model, language: "es") == text)
        }
        // Freed while a dictation is being transcribed: that dictation still comes back.
        let file = try Self.say("Paulina", "Mañana compramos pan y leche en el mercado.")
        defer { try? FileManager.default.removeItem(at: file) }
        let running = Task { try await parakeet.transcribe(file, model: Parakeet.model, language: "es") }
        try await Task.sleep(for: .milliseconds(5))
        parakeet.unload()
        #expect(try await running.value.contains("mercado"))
    }

    @Test("Unified English hears English with punctuation, a short word too, and picking Ultra replaces it",
          .enabled(if: Parakeet.Variant.unifiedEnglish.status == .ready))
    func realUnified() async throws {
        let parakeet = ParakeetTranscriber()
        try await parakeet.load(Parakeet.unifiedEnglish)
        #expect(parakeet.loadedModel == Parakeet.unifiedEnglish && parakeet.residency(of: Parakeet.model) == .off)
        for text in ["This is a quick dictation test.", "Yes."] {
            let file = try Self.say("Samantha", text)
            defer { try? FileManager.default.removeItem(at: file) }
            // The language setting is ignored: Español chosen still gives English.
            #expect(try await parakeet.transcribe(file, model: Parakeet.unifiedEnglish, language: "es") == text)
        }
        if Parakeet.Variant.ultra.status == .ready {
            try await parakeet.load(Parakeet.model)
            #expect(parakeet.loadedModel == Parakeet.model && parakeet.residency(of: Parakeet.unifiedEnglish) == .off)
        }
        parakeet.unload()
        #expect(parakeet.loadedModel == nil)
    }

    static func say(_ voice: String, _ text: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "vtt-say-\(UUID()).m4a")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", file.path, "--file-format=m4af", "--data-format=aac", text]
        try say.run()
        say.waitUntilExit()
        return file
    }
}
