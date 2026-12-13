import Foundation
import Observation

/// What Settings keeps about transcription: which engine, which whisper model, and the languages added to the picker.
@MainActor @Observable
final class TranscriptionSettings {
    static let shared = TranscriptionSettings()
    private static let defaults = UserDefaults.standard

    var engine: Core.EngineKind { didSet { Self.defaults.set(engine.rawValue, forKey: "engine") } }
    var whisperModel: String { didSet { Self.defaults.set(whisperModel, forKey: "whisperModel") } }
    /// Codes of whisper languages added to the picker, after the built-in ones.
    private(set) var addedLanguages: [String] { didSet { Self.defaults.set(addedLanguages, forKey: "addedLanguages") } }

    init() {
        engine = Self.defaults.string(forKey: "engine").flatMap(Core.EngineKind.init(rawValue:)) ?? .whisper
        whisperModel = Self.defaults.string(forKey: "whisperModel") ?? Core.defaultWhisperModel
        addedLanguages = Self.defaults.stringArray(forKey: "addedLanguages") ?? []
    }

    /// The picker's languages.
    var languages: [Core.Language] { Core.languages(added: addedLanguages) }

    /// Adds a language by code or English name. Returns false for a name whisper does not know.
    @discardableResult func addLanguage(_ name: String) -> Bool {
        guard let code = Core.resolveLanguage(name) else { return false }
        if !addedLanguages.contains(code) && !Core.languages().contains(where: { $0.code == code }) { addedLanguages.append(code) }
        return true
    }

    func removeLanguage(_ code: String) { addedLanguages.removeAll { $0 == code } }

    var whisperModelInfo: Core.WhisperModel? { Core.whisperModels.first { $0.name == whisperModel } }

    /// What the manifest records as the model of a transcript.
    var modelLabel: String {
        switch engine {
        case .whisper: whisperModel
        case .apple: "apple-speech-analyzer"
        case .parakeet: "parakeet-tdt-0.6b-v3"
        }
    }
}
