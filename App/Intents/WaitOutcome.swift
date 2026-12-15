import Foundation

/// What Wait for Meeting does once the transcription service has stopped working on a folder. Pure, so a test
/// covers every state without running a transcription.
enum WaitOutcome: Equatable {
    case done
    case failed(String)

    enum Finished: Equatable { case finished, failed(String), stopped }

    /// `finished` is how the run for this folder ended, nil when none was recorded; then only the transcript on disk
    /// says whether it was transcribed.
    static func resolve(finished: Finished?, transcriptOnDisk: Bool) -> WaitOutcome {
        switch finished {
        case .finished: return .done
        case .failed(let message): return .failed(message)
        case .stopped: return .failed(String(localized: "The transcription was stopped before it finished."))
        case nil: return transcriptOnDisk ? .done : .failed(String(localized: "This meeting was not transcribed."))
        }
    }
}

/// Which transcription runs are going and how each ended, per meeting folder. Wait for Meeting reads it, so what a
/// window does to the service's on-screen state (dismissing it, starting another meeting) cannot change a run's outcome.
@MainActor
final class RunLedger {
    private var tasks: [URL: Task<Void, Never>] = [:]
    private var outcomes: [URL: WaitOutcome.Finished] = [:]

    /// A meeting opened through a link or from Finder reaches its folder by another path, so paths are compared resolved.
    nonisolated static func key(_ folder: URL) -> URL { folder.resolvingSymlinksInPath().standardizedFileURL }

    func begin(_ folder: URL, task: Task<Void, Never>) {
        let key = Self.key(folder)
        tasks[key] = task
        outcomes[key] = nil
    }

    /// Called as the run's last step, after chapters and automatic actions. A run that a newer one on the same folder
    /// replaced (Transcribe Again while its chapters ran) records nothing, so it cannot end the newer run early.
    func finish(_ folder: URL, _ outcome: WaitOutcome.Finished, task: Task<Void, Never>?) {
        let key = Self.key(folder)
        guard tasks[key] == task else { return }
        outcomes[key] = outcome
        tasks[key] = nil
    }

    func wait(for folder: URL) async -> WaitOutcome {
        let key = Self.key(folder)
        if let task = tasks[key] { await task.value }
        let onDisk = FileManager.default.fileExists(atPath: key.appendingPathComponent("transcript.md").path)
        return WaitOutcome.resolve(finished: outcomes[key], transcriptOnDisk: onDisk)
    }
}
