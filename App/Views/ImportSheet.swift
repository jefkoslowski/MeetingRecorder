import SwiftUI

/// What to do with a dropped or chosen audio file: its language and how many people speak in it.
struct ImportSheet: View {
    var url: URL
    var onImport: (_ language: String, _ speakers: Int) -> Void
    var onCancel: () -> Void
    @State private var language = UserDefaults.standard.string(forKey: "language") ?? "auto"
    /// 0 is Automatic.
    @State private var speakers = 0
    private let settings = TranscriptionSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import audio").font(.headline)
            Form {
                Section {
                    LabeledContent("File") {
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    Picker("Language", selection: $language) {
                        ForEach(settings.languages) { Text($0.code == "auto" ? String(localized: "Auto-detect") : Self.name($0)).tag($0.code) }
                    }
                    Picker("Speakers", selection: $speakers) {
                        Text("Automatic").tag(0)
                        ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                    }
                } footer: {
                    Text("The file is copied into a new meeting in your Meetings folder and transcribed on this Mac. Voices are told apart and labelled Speaker 1, Speaker 2, and so on.")
                }
            }
            .formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Import") { onImport(language, speakers) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private static func name(_ language: Core.Language) -> String {
        Locale.current.localizedString(forLanguageCode: language.code)?.localizedCapitalized ?? language.label
    }
}
