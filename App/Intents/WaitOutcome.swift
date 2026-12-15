import Foundation

/// What Wait for Meeting does once the transcription service has stopped working on a folder. Pure, so a test
/// covers every state without running a transcription.
enum WaitOutcome: Equatable {
    case done
    case failed(String)

    enum Finished: Equatable { case finished, failed(String), stopped }

    /// `finished` is the state the service holds for this folder, nil when the service has moved on to another meeting
    /// or never saw this one; then only the transcript on disk says whether it was transcribed.
    static func resolve(finished: Finished?, transcriptOnDisk: Bool) -> WaitOutcome {
        switch finished {
        case .finished: return .done
        case .failed(let message): return .failed(message)
        case .stopped: return .failed(String(localized: "The transcription was stopped before it finished."))
        case nil: return transcriptOnDisk ? .done : .failed(String(localized: "This meeting was not transcribed."))
        }
    }
}
