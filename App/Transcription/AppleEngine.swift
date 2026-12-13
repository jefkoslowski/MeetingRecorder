import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// Apple's SpeechAnalyzer with a SpeechTranscriber and the system's own language assets. The glued audio goes through a
/// temporary file, which the analyzer reads and converts itself; the words come back with their time ranges.
actor AppleEngine: SpeechEngine {
    /// The locale the system supports for a language code: the user's own region when there is one, else the first.
    static func locale(for code: String) async -> Locale? {
        let supported = await SpeechTranscriber.supportedLocales
        let matching = supported.filter { $0.language.languageCode?.identifier == code }
        let preferred = Locale.current.region?.identifier
        return matching.first { $0.region?.identifier == preferred } ?? matching.first
    }

    /// Codes of the languages the system can transcribe, and which of them have their assets installed.
    static func languageSupport() async -> (supported: Set<String>, installed: Set<String>) {
        let code: (Locale) -> String? = { $0.language.languageCode?.identifier }
        let supported = Set(await SpeechTranscriber.supportedLocales.compactMap(code))
        let installed = Set(await SpeechTranscriber.installedLocales.compactMap(code))
        return (supported, installed)
    }

    private var ready = false
    private var preparedLanguage: String?

    /// With "auto" the Mac's own language is tried first; `NLLanguageRecognizer` names what the text really was.
    static func systemLanguage() async -> String {
        for preferred in Locale.preferredLanguages {
            let code = Locale(identifier: preferred).language.languageCode?.identifier
            if let code, await locale(for: code) != nil { return code }
        }
        return "en"
    }

    func prepare(language: String, progress: @escaping @Sendable (Double?) -> Void) async throws {
        let code = language == "auto" ? await Self.systemLanguage() : language
        guard SpeechTranscriber.isAvailable else {
            throw TranscriptionError.failed(String(localized: "Apple’s speech recognition is not available on this Mac."))
        }
        guard let locale = await Self.locale(for: code) else {
            throw TranscriptionError.unsupportedLanguage(engine: "Apple speech recognition", language: Locale.current.localizedString(forLanguageCode: code) ?? code)
        }
        let transcriber = Self.makeTranscriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let observer = Task {
                while !Task.isCancelled {
                    progress(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer { observer.cancel() }
            try await request.downloadAndInstall()
        }
        progress(nil)
        ready = true
        preparedLanguage = code
    }

    func release() async {
        ready = false
        preparedLanguage = nil
        for held in await AssetInventory.reservedLocales { await AssetInventory.release(reservedLocale: held) }
    }

    func run(audio: [Float], language: String, onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> EngineResult {
        guard ready, let first = await Self.locale(for: preparedLanguage ?? "en") else { throw TranscriptionError.failed("The speech assets are not ready.") }
        var words = try await transcribe(audio: audio, locale: first, onLine: onLine, progress: progress)
        // "Auto": the first pass used the Mac's language. When the words are in another language the system also
        // knows, one more pass in that language replaces them.
        var used = preparedLanguage ?? "en"
        if language == "auto" {
            let text = words.map(\.text).joined(separator: " ")
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if let found = recognizer.dominantLanguage?.rawValue.split(separator: "-").first.map(String.init), found != used,
               text.split(separator: " ").count >= 4,
               let other = await Self.locale(for: found) {
                let again = Self.makeTranscriber(other)
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [again]) { try await request.downloadAndInstall() }
                words = try await transcribe(audio: audio, locale: other, onLine: onLine, progress: progress)
                used = found
            }
        }
        // The system allows five locales to be allocated at a time; a locale this engine used must not stay held.
        for held in await AssetInventory.reservedLocales { await AssetInventory.release(reservedLocale: held) }
        return EngineResult(words: words, language: language == "auto" ? used : language)
    }

    /// A transcriber serves one analyzer once: a second pass over another side gets a new one.
    private static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    private func transcribe(audio: [Float], locale: Locale, onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> [Core.EngineWord] {
        let transcriber = Self.makeTranscriber(locale)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-recorder-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else { return [] }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let chunk = 16_000 * 60
            var offset = 0
            while offset < audio.count {
                let n = min(chunk, audio.count - offset)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
                buffer.frameLength = AVAudioFrameCount(n)
                audio.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + offset, count: n) }
                try file.write(from: buffer)
                offset += n
            }
        }
        let total = Double(audio.count) / 16_000
        let collector = Task { () -> [Core.EngineWord] in
            var words: [Core.EngineWord] = []
            var segment = 0
            for try await result in transcriber.results {
                var line = ""
                var first: Int64?
                var last: Int64 = 0
                for run in result.text.runs {
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, let range = run.audioTimeRange else { continue }
                    let start = Int64(range.start.seconds * 1000)
                    let end = Int64(range.end.seconds * 1000)
                    // A run can hold several words: they share its time, split evenly.
                    let parts = text.split(separator: " ").map(String.init)
                    for (i, part) in parts.enumerated() {
                        let step = (end - start) / Int64(parts.count)
                        words.append(Core.EngineWord(text: part, startMs: start + step * Int64(i), endMs: start + step * Int64(i + 1), noSpeech: 0, segment: segment))
                    }
                    line += (line.isEmpty ? "" : " ") + text
                    first = first ?? start
                    last = end
                }
                if let first { onLine(EngineLine(startMs: first, endMs: last, text: line)) }
                progress(min(1, Double(last) / 1000 / max(total, 1)))
                segment += 1
            }
            return words
        }
        do {
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: url)
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await collector.value
        } catch {
            collector.cancel()
            throw error
        }
    }
}
