import SwiftUI

/// In the recording view: the speech model the chosen engine needs, with its download and progress, until it is there.
struct ModelBanner: View {
    var language: String
    private let models = ModelManager.shared
    private let settings = TranscriptionSettings.shared

    var body: some View {
        let engine = settings.engine
        switch models.status(of: engine, language: language) {
        case .ready:
            EmptyView()
        case .missing, .failed:
            VStack(alignment: .leading, spacing: 8) {
                Label(title(engine), systemImage: "arrow.down.circle").font(.headline)
                Text(detail(engine)).font(.callout).foregroundStyle(.secondary)
                if case .failed(let why) = models.status(of: engine, language: language) { Text(why).font(.callout).foregroundStyle(.orange) }
                Button("Download") { models.download(engine, language: language) }.accessibilityLabel(Text("Download \(modelName(engine))"))
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 8) {
                Label(title(engine), systemImage: "arrow.down.circle").font(.headline)
                if let fraction { ProgressView(value: fraction) { Text("Downloading…") } currentValueLabel: { Text(fraction, format: .percent.precision(.fractionLength(0))) } }
                else { ProgressView { Text("Preparing…") } }
                Button("Cancel", role: .cancel) { models.cancel(engine) }.accessibilityLabel(Text("Cancel download of \(modelName(engine))"))
            }
        }
    }

    private func modelName(_ engine: Core.EngineKind) -> String {
        switch engine {
        case .whisper: "Whisper \(settings.whisperModel)"
        case .parakeet: "Parakeet v3"
        case .apple: String(localized: "Apple speech recognition")
        }
    }

    private func title(_ engine: Core.EngineKind) -> LocalizedStringKey {
        switch engine {
        case .whisper: "Speech model needed: Whisper \(settings.whisperModel)"
        case .parakeet: "Speech model needed: Parakeet v3"
        case .apple: "Language assets needed for Apple speech recognition"
        }
    }

    private func detail(_ engine: Core.EngineKind) -> LocalizedStringKey {
        switch engine {
        case .whisper: "Transcripts are made on this Mac. The model is a one-time download of about \(ModelSize.text(megabytes: models.sizeMB(of: .whisper) ?? 0))."
        case .parakeet: "Transcripts are made on this Mac. The model is a one-time download of about \(ModelSize.text(megabytes: models.sizeMB(of: .parakeet) ?? 0))."
        case .apple: "macOS downloads the language once and keeps it for every app."
        }
    }
}
