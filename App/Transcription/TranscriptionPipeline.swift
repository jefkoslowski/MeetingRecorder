import Foundation

/// What a transcription reports while it runs.
struct TranscriptionReporter: Sendable {
    /// What is happening: "Reading audio", "Finding speakers", ...
    var stage: @Sendable (String) -> Void = { _ in }
    /// 0...1, or nil when the step cannot say how far it is.
    var progress: @Sendable (Double?) -> Void = { _ in }
    /// A recognised line with its speaker, "Speaker: text".
    var line: @Sendable (String) -> Void = { _ in }
}

/// The engines and models stay loaded between meetings: a 1.6 GB model takes seconds to load, not to be repeated for each one.
actor EngineCache {
    static let shared = EngineCache()
    private var engines: [String: any SpeechEngine] = [:]
    private var diarizer: Diarizer?

    func engine(_ kind: Core.EngineKind, model: Core.WhisperModel?) -> any SpeechEngine {
        let key = kind.rawValue + (model?.name ?? "")
        if let cached = engines[key] { return cached }
        let made: any SpeechEngine
        switch kind {
        case .whisper: made = WhisperEngine(model: model ?? Core.whisperModels.first { $0.name == Core.defaultWhisperModel }!)
        case .apple: made = AppleEngine()
        case .parakeet: made = ParakeetEngine()
        }
        engines[key] = made
        return made
    }

    func sharedDiarizer() -> Diarizer {
        if let diarizer { return diarizer }
        let made = Diarizer()
        diarizer = made
        return made
    }
}

/// Port of the original's `transcribe` and `transcribe_single`: each side in its own pass over the stretches with sound,
/// the speaker model on each side, and the core turning the engine's words into lines.
enum TranscriptionPipeline {
    struct Output: Sendable {
        var json: String
        var segments: [Core.Segment]
        var language: String
    }

    static func run(sources: Core.Sources, language: String, speakers: Int, engine kind: Core.EngineKind, model: Core.WhisperModel?, report: TranscriptionReporter) async throws -> Output {
        report.stage(String(localized: "Reading audio"))
        report.progress(nil)
        let job: Core.Transcription
        switch sources {
        case .call(let mic, let computer):
            async let m = Task.detached { try mic.map { try AudioLoader.speechSamples(of: $0) } ?? [] }.value
            async let c = Task.detached { try computer.map { try AudioLoader.speechSamples(of: $0) } ?? [] }.value
            let (micSamples, computerSamples) = try await (m, c)
            job = Core.Transcription(mic: micSamples, computer: computerSamples)
        case .single(let file):
            let samples = try await Task.detached { try AudioLoader.speechSamples(of: file) }.value
            job = Core.Transcription(imported: samples)
        }
        try Task.checkCancellation()
        if job.info.empty {
            report.progress(1)
            return finish(job, language: language)
        }

        // Voices first, so the live lines can already say who is talking. A missing speaker model is no reason to fail the transcript.
        let diarizer = await EngineCache.shared.sharedDiarizer()
        var diarizerReady = false
        for side in job.info.kinds.indices {
            let imported = job.info.kinds[side] == "imported"
            if imported && speakers == 1 { job.setVoices(side: side, raw: nil, speakers: 1); continue }
            guard side < job.info.voice.count, job.info.voice[side] else { job.setVoices(side: side, raw: [], speakers: speakers); continue }
            do {
                report.stage(String(localized: "Finding speakers"))
                if !diarizerReady {
                    try await diarizer.prepare { fraction in
                        report.progress(fraction)
                        if fraction != nil { report.stage(String(localized: "Downloading the speaker model")) }
                    }
                    diarizerReady = true
                }
                report.stage(String(localized: "Finding speakers"))
                report.progress(nil)
                let raw = try await diarizer.turns(of: job.audio(side: side, voice: true))
                job.setVoices(side: side, raw: raw, speakers: imported ? speakers : 0)
            } catch is CancellationError {
                throw TranscriptionError.cancelled
            } catch {
                NSLog("Telling voices apart failed: %@", error.localizedDescription)
                job.setVoices(side: side, raw: nil, speakers: imported ? speakers : 0)
            }
            try Task.checkCancellation()
        }

        let engine = await EngineCache.shared.engine(kind, model: model)
        report.stage(String(localized: "Loading the speech model"))
        try await engine.prepare(language: language) { fraction in
            report.progress(fraction)
            if fraction != nil { report.stage(String(localized: "Downloading the speech model")) } else { report.stage(String(localized: "Loading the speech model")) }
        }
        try Task.checkCancellation()

        var current = language
        var detected: String?
        var done = 0.0
        for side in job.info.order {
            let share = job.info.shares[side]
            let audio = job.audio(side: side, voice: false)
            report.stage(String(localized: "Transcribing"))
            report.progress(done)
            let base = done
            let result = try await engine.run(audio: audio, language: current, onLine: { line in
                if let text = job.liveLine(side: side, startMs: line.startMs, endMs: line.endMs, text: line.text) { report.line(text) }
            }, progress: { fraction in report.progress(base + share * fraction) })
            job.add(words: result.words, side: side)
            // With "auto" the side with the most sound decides the language of both.
            if current == "auto", let found = result.language { current = found; detected = found }
            done += share
        }
        report.progress(1)
        return finish(job, language: current == "auto" ? (detected ?? "auto") : current)
    }

    private static func finish(_ job: Core.Transcription, language: String) -> Output {
        let done = job.finish(language: language)
        return Output(json: done.json, segments: done.segments, language: done.language)
    }
}
