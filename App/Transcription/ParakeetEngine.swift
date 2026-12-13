import FluidAudio
import NaturalLanguage
import Foundation

/// NVIDIA Parakeet TDT 0.6B v3 as a Core ML model on the Neural Engine, through FluidAudio. It detects the language itself
/// (25 European languages). The glued audio goes through in windows cut at the pauses between stretches of sound, so
/// progress and recognised lines advance through a long meeting.
actor ParakeetEngine: SpeechEngine {
    private var manager: AsrManager?

    func prepare(language: String, progress: @escaping @Sendable (Double?) -> Void) async throws {
        if language != "auto", !Core.supports(.parakeet, language: language) {
            throw TranscriptionError.unsupportedLanguage(engine: "Parakeet v3", language: Locale.current.localizedString(forLanguageCode: language) ?? language)
        }
        if manager != nil { return }
        let models = try await AsrModels.downloadAndLoad(version: .v3, progressHandler: { update in
            if case .compiling = update.phase { progress(nil) } else { progress(update.fractionCompleted) }
        })
        progress(nil)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    func release() async {
        let active = manager
        manager = nil
        await active?.cleanup()
        // AsrManager.cleanup clears FluidAudio's shared MLMultiArray cache in a detached task; yield so it runs before memory reclaim.
        await Task.yield()
    }

    func run(audio: [Float], language: String, onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> EngineResult {
        guard let manager else { throw TranscriptionError.failed("The speech model is not loaded.") }
        var words: [Core.EngineWord] = []
        var segment = 0
        var detectedText = ""
        for range in Windows.split(audio) {
            try Task.checkCancellation()
            let window = Array(audio[range])
            // Windows made only of the glue's silence have nothing to recognise.
            guard window.contains(where: { abs($0) > 0.0005 }) else { continue }
            var state = TdtDecoderState.make()
            let result = try await manager.transcribe(window, decoderState: &state)
            let offset = Int64(Double(range.lowerBound) / 16_000 * 1000)
            let timed = buildWordTimings(from: result.tokenTimings ?? [])
            var lineStart: Int64?
            var lineWords: [String] = []
            var lineEnd: Int64 = 0
            func flushLine() {
                if let lineStart, !lineWords.isEmpty { onLine(EngineLine(startMs: lineStart, endMs: lineEnd, text: lineWords.joined(separator: " "))) }
                lineStart = nil; lineWords = []
            }
            for word in timed {
                let text = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = offset + Int64(word.startTime * 1000)
                let end = offset + Int64(word.endTime * 1000)
                words.append(Core.EngineWord(text: text, startMs: start, endMs: end, noSpeech: 0, segment: segment))
                lineStart = lineStart ?? start
                lineEnd = end
                lineWords.append(text)
                detectedText += text + " "
                // A sentence end starts a new segment, so a stock phrase is only suspicious on its own.
                if text.last.map({ ".?!…".contains($0) }) == true { flushLine(); segment += 1 }
            }
            flushLine()
            segment += 1
            progress(Double(range.upperBound) / Double(max(audio.count, 1)))
        }
        return EngineResult(words: words, language: language == "auto" ? Self.detect(detectedText) : language)
    }

    /// Parakeet does not report the language it heard; the text it produced tells.
    private static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue.split(separator: "-").first.map(String.init)
    }
}
