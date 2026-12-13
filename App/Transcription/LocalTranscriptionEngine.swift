import Foundation

/// The library's "Transcribe again" goes through the hub with this engine: the same pipeline and settings as a new
/// recording, without the progress view. The transcript is written into the meeting folder when it finishes.
struct LocalTranscriptionEngine: TranscriptionEngine {
    func transcribe(meeting: URL, language: String) async throws {
        guard let sources = Core.sources(of: meeting) else {
            throw TranscriptionError.failed(String(localized: "This meeting has no audio to transcribe."))
        }
        let settings = await TranscriptionSettings.shared
        let output = try await TranscriptionPipeline.run(
            sources: sources, language: language, speakers: 0, engine: settings.engine, model: settings.whisperModelInfo,
            report: TranscriptionReporter(stage: { _ in }, progress: { _ in }, line: { _ in }))
        let label = await settings.modelLabel
        if let error = Core.writeTranscript(folder: meeting, json: output.json, date: TranscriptionService.date(of: meeting), model: label) {
            throw TranscriptionError.failed(error)
        }
        await AfterTranscript.run(meeting: meeting)
    }
}
