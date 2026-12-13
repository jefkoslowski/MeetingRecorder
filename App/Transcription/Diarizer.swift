import FluidAudio
import Foundation

/// Who speaks when: NVIDIA's Nemotron 3 Diarization on the Neural Engine, through FluidAudio. It follows up to eight
/// speakers, also when they talk at the same time. Its stretches go to the core, which numbers the speakers.
final class Diarizer: @unchecked Sendable {
    private let config = Nemotron3Config.fast32
    private var diarizer: Nemotron3Diarizer?

    func prepare(progress: @escaping @Sendable (Double?) -> Void) async throws {
        if diarizer != nil { return }
        let models = try await Nemotron3Models.loadFromHuggingFace(config: config, progressHandler: { update in
            if case .compiling = update.phase { progress(nil) } else { progress(update.fractionCompleted) }
        })
        progress(nil)
        diarizer = Nemotron3Diarizer(config: config, models: models)
    }

    /// Stretches (start ms, end ms, speaker index) of a 16 kHz mono track.
    func turns(of samples: [Float]) async throws -> [(Int64, Int64, Int32)] {
        guard let diarizer else { throw TranscriptionError.failed("The speaker model is not loaded.") }
        return try await Task.detached(priority: .userInitiated) {
            let (probabilities, frames) = try diarizer.processComplete(samples)
            return Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames)
                .map { (Int64($0.startSeconds * 1000), Int64($0.endSeconds * 1000), Int32($0.speakerIndex)) }
        }.value
    }
}
