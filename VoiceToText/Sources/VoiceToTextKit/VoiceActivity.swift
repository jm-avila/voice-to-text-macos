import Foundation

/// Something said, then a pause: what the voice command listener checks for a phrase.
public struct Utterance: Equatable, Sendable {
    /// The speech, 16 kHz mono, with a little quiet on both sides. Only its last
    /// `window` seconds when it was longer.
    public var samples: [Float]
    /// How long the person talked before the pause.
    public var seconds: Double
    /// All of it is in `samples`: short enough to be a command and nothing else.
    public var isWhole: Bool
}

/// Finds utterances in the microphone's audio by level alone, so the speech
/// recognizer runs only on a short clip after someone spoke and stopped, never
/// on silence or on a long stretch of talk. That keeps always-on listening cheap.
///
/// A frame (20 ms) is speech when it is well above the room's noise, which is
/// followed down at once and up slowly. An utterance ends after `pause` seconds
/// without speech.
public struct UtteranceDetector: Sendable {
    public static let frame = WAV.rate / 50
    /// Quieter than this (-52 dBFS) is never speech, however quiet the room.
    static let quietest: Float = 0.0025
    /// Quieter than this (-66 dBFS) is digital silence (a muted input, a device switch):
    /// it says nothing about the room, so the noise is not followed down to it.
    static let digitalSilence: Float = 0.0005
    /// Speech is this many times the room's noise.
    static let overNoise: Float = 3.5
    /// The first guess at the room's noise is never above this (-40 dBFS): the
    /// microphone may open on someone already talking.
    static let loudestRoom: Float = 0.01
    /// Quiet kept on each side of the clip.
    static let margin = WAV.rate / 5

    public var pause: Double
    public var window: Double
    public var minSpeech: Double

    /// The last seconds of audio, and the index (since the start) of its first sample.
    private var audio: [Float] = []
    private var origin = 0
    /// Samples already measured, since the start.
    private var measured = 0
    private var noise: Float?
    /// Where the utterance being said began and where its last speech ended.
    private var began: Int?
    private var lastSpeech = 0
    private var speechFrames = 0
    /// Speech frames in a row, before an utterance begins: one click is not speech.
    private var run = 0

    public init(pause: Double = 0.55, window: Double = 4, minSpeech: Double = 0.25) {
        self.pause = pause
        self.window = window
        self.minSpeech = minSpeech
    }

    /// Forgets what it heard so far (the microphone changed hands).
    public mutating func reset() {
        self = UtteranceDetector(pause: pause, window: window, minSpeech: minSpeech)
    }

    /// Adds audio. Returns each utterance that just ended.
    public mutating func append(_ samples: [Float]) -> [Utterance] {
        var found: [Utterance] = []
        audio += samples
        while measured + Self.frame <= origin + audio.count {
            let start = measured - origin
            let level = Self.level(audio[start ..< start + Self.frame])
            measured += Self.frame
            let room = noise ?? min(level, Self.loudestRoom)
            let isSpeech = level > max(Self.quietest, room * Self.overNoise)
            // Down at once, up slowly (twice as loud after 9 s): a pause between words resets it.
            // Digital silence would pin it near zero, and the room would then count as speech for many seconds.
            if level >= Self.digitalSilence { noise = min(level, room * 1.0015) }
            if isSpeech {
                run += 1
                if began == nil, run >= 2 {
                    began = measured - run * Self.frame
                    speechFrames = run - 1
                }
                if began != nil {
                    speechFrames += 1
                    lastSpeech = measured
                }
            } else {
                run = 0
                if let from = began, Double(measured - lastSpeech) / Double(WAV.rate) >= pause {
                    if Double(speechFrames * Self.frame) / Double(WAV.rate) >= minSpeech {
                        found.append(utterance(from: from, to: lastSpeech))
                    }
                    began = nil
                    speechFrames = 0
                }
            }
        }
        forget()
        return found
    }

    private func utterance(from: Int, to: Int) -> Utterance {
        let limit = Int(window * Double(WAV.rate))
        let start = max(origin, from - Self.margin, to - limit)
        let end = min(origin + audio.count, to + Self.margin)
        return Utterance(samples: Array(audio[(start - origin) ..< (end - origin)]),
                         seconds: Double(to - from) / Double(WAV.rate), isWhole: to - from <= limit)
    }

    /// Keeps what a clip can still need: the window, its margins, and the pause.
    private mutating func forget() {
        let keep = Int((window + pause) * Double(WAV.rate)) + 2 * Self.margin + Self.frame
        if audio.count > keep * 2 {
            let extra = audio.count - keep
            audio.removeFirst(extra)
            origin += extra
        }
    }

    /// Root mean square: 0 is silence, 1 is full scale.
    static func level(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
}
