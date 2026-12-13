import Foundation

/// What a pass of an engine over one side's glued audio gives back.
struct EngineResult: Sendable {
    var words: [Core.EngineWord]
    /// The language the engine detected, as a code, when it can tell.
    var language: String?
}

/// A recognised line while the engine runs: times in the glued audio.
struct EngineLine: Sendable {
    var startMs: Int64
    var endMs: Int64
    var text: String
}

enum TranscriptionError: LocalizedError {
    case cancelled
    case modelMissing(String)
    case unsupportedLanguage(engine: String, language: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: String(localized: "The transcription was cancelled.")
        case .modelMissing(let name): String(localized: "The speech model “\(name)” is not downloaded.")
        case .unsupportedLanguage(let engine, let language): String(localized: "\(engine) does not transcribe \(language). Pick another language or another engine in Settings.")
        case .failed(let why): why
        }
    }
}

/// A speech-to-text engine. It loads for a transcription pass over the glued audio of each side (16 kHz mono,
/// only the stretches with sound), returns words with times, and releases its model once the pass ends.
protocol SpeechEngine: ReleasableModel {
    /// Downloads and loads what the engine needs. `progress` takes 0...1 while something downloads, nil while it only loads.
    func prepare(language: String, progress: @escaping @Sendable (Double?) -> Void) async throws
    /// `language` is a code or "auto". `onLine` gets each line as it is recognised; `progress` 0...1 for this pass.
    func run(audio: [Float], language: String, onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> EngineResult
}

/// A speaker diarization model that loads for the diarization pass and releases its weights before speech recognition loads.
protocol VoiceDiarizer: ReleasableModel {
    func prepare(progress: @escaping @Sendable (Double?) -> Void) async throws
    func turns(of samples: [Float]) async throws -> [(Int64, Int64, Int32)]
}

/// The shared helper: engines that return a whole text per window get their audio cut into windows at the pauses
/// the core glued between stretches of sound, so progress and live lines advance through a long meeting.
enum Windows {
    /// Sample ranges of at most `maxSeconds`, cut in the longest run of near-silence near the end of each window.
    static func split(_ audio: [Float], maxSeconds: Double = 25, rate: Double = 16_000) -> [Range<Int>] {
        let maxLen = Int(maxSeconds * rate)
        guard audio.count > maxLen else { return audio.isEmpty ? [] : [0..<audio.count] }
        var ranges: [Range<Int>] = []
        var start = 0
        let frame = Int(rate * 0.02)
        while start < audio.count {
            let hardEnd = min(start + maxLen, audio.count)
            if hardEnd == audio.count { ranges.append(start..<hardEnd); break }
            // Search the last 8 s of the window for the quietest 0.5 s; the core's glue pauses are exact zeros.
            let searchStart = max(start + Int(rate), hardEnd - Int(8 * rate))
            var best = hardEnd
            var bestEnergy = Float.greatestFiniteMagnitude
            let span = Int(0.5 * rate)
            var i = searchStart
            while i + span <= hardEnd {
                var energy: Float = 0
                var j = i
                while j < i + span { energy += audio[j] * audio[j]; j += frame / 2 }
                if energy < bestEnergy { bestEnergy = energy; best = i + span / 2 }
                i += frame
            }
            ranges.append(start..<best)
            start = best
        }
        return ranges
    }
}
