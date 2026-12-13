import FluidAudio
import Foundation
import Observation

/// What the three engines need on disk, and the downloads Settings and the start view start: a whisper model file, the
/// Parakeet Core ML models, Apple's language assets.
@MainActor @Observable
final class ModelManager {
    static let shared = ModelManager()

    enum Status: Equatable {
        case ready
        case missing
        case downloading(Double?)
        case failed(String)
    }

    private(set) var whisper: [String: Status] = [:]
    private(set) var parakeet: Status = .missing
    private(set) var apple: Status = .missing
    /// Languages the system can transcribe and the ones whose assets are installed.
    private(set) var appleSupported: Set<String> = []
    private(set) var appleInstalled: Set<String> = []

    private var tasks: [String: Task<Void, Never>] = [:]
    private let settings = TranscriptionSettings.shared

    func refresh() async {
        for model in Core.whisperModels {
            if case .downloading = whisper[model.name] { continue }
            whisper[model.name] = ModelStore.isInstalled(model) ? .ready : .missing
        }
        if case .downloading = parakeet {} else {
            parakeet = AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3)) ? .ready : .missing
        }
        let support = await AppleEngine.languageSupport()
        appleSupported = support.supported
        appleInstalled = support.installed
        if case .downloading = apple {} else { apple = .ready }
    }

    /// Whether the chosen engine can start without downloading anything for `language`.
    func status(of engine: Core.EngineKind, language: String) -> Status {
        switch engine {
        case .whisper: return whisper[settings.whisperModel] ?? .missing
        case .parakeet: return parakeet
        case .apple:
            let code = language == "auto" ? (Locale.current.language.languageCode?.identifier ?? "en") : language
            if case .downloading = apple { return apple }
            return appleInstalled.contains(code) || !appleSupported.contains(code) ? .ready : .missing
        }
    }

    /// The download size to show, in MB, for an engine; nil when it is not a fixed number.
    func sizeMB(of engine: Core.EngineKind) -> Int? {
        switch engine {
        case .whisper: settings.whisperModelInfo?.sizeMB
        case .parakeet: 650
        case .apple: nil
        }
    }

    func download(_ engine: Core.EngineKind, language: String) {
        let key = engine.rawValue
        guard tasks[key] == nil else { return }
        set(engine, .downloading(0))
        tasks[key] = Task { [weak self] in
            guard let self else { return }
            do {
                let sink: @Sendable (Double?) -> Void = { fraction in Task { @MainActor in ModelManager.shared.set(engine, .downloading(fraction)) } }
                switch engine {
                case .whisper:
                    guard let model = settings.whisperModelInfo else { return }
                    try await ModelStore.download(model, progress: { sink($0) })
                case .parakeet:
                    // Download and compile-warm inside a short-lived worker so Core ML caches never linger in the GUI app.
                    try await TranscriptionWorker.downloadParakeet(progress: sink)
                case .apple:
                    let apple = AppleEngine()
                    let outcome: Result<Void, Error>
                    do {
                        try await apple.prepare(language: language, progress: sink)
                        outcome = .success(())
                    } catch {
                        outcome = .failure(error)
                    }
                    await apple.release()
                    try outcome.get()
                }
                await self.refresh()
                self.set(engine, .ready)
            } catch is CancellationError {
                await self.refresh()
            } catch {
                self.set(engine, .failed(error.localizedDescription))
            }
            self.tasks[key] = nil
        }
    }

    func cancel(_ engine: Core.EngineKind) { tasks[engine.rawValue]?.cancel() }

    private func set(_ engine: Core.EngineKind, _ status: Status) {
        switch engine {
        case .whisper: whisper[settings.whisperModel] = status
        case .parakeet: parakeet = status
        case .apple: apple = status
        }
    }
}
