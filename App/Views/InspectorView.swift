import SwiftUI

/// The inspector (Option-Command-I): name, one field per speaker, chapters and the language.
struct InspectorView: View {
    @Bindable var model: MeetingModel
    let onRenamed: (URL) -> Void
    private let hub = TranscriptionHub.shared
    private let chapters = ChaptersService.shared

    var body: some View {
        Form {
            if let info = model.info {
                Section("Meeting") {
                    CommitField(title: "Name", value: info.manifest.title) { name in
                        if let new = model.rename(to: name) { onRenamed(new) }
                    }
                    LabeledContent("Date", value: Date(timeIntervalSince1970: TimeInterval(info.manifest.startedAt)).formatted(date: .abbreviated, time: .shortened))
                    if info.manifest.durationSecs > 0 { LabeledContent("Duration", value: Core.formatElapsed(info.manifest.durationSecs)) }
                }
                Section {
                    ForEach(Array(info.manifest.speakers.enumerated()), id: \.offset) { index, name in
                        CommitField(title: LocalizedStringKey(label(info, index)), value: name, prompt: label(info, index)) { model.setSpeaker(index, name: $0) }
                    }
                } header: {
                    Text("Speakers")
                } footer: {
                    Text("Speakers given the same name are one person.")
                }
                Section("Chapters") {
                    if info.manifest.chapters.isEmpty {
                        Text("No chapters yet.").foregroundStyle(.secondary)
                    }
                    ForEach(info.manifest.chapters, id: \.self) { chapter in
                        Button {
                            model.seek(toMs: chapter.startMs)
                            model.player.play()
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(Core.formatElapsed(chapter.startMs / 1000)).monospacedDigit().foregroundStyle(.secondary)
                                Text(chapter.title).multilineTextAlignment(.leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    // Absent, not disabled, when there is no agent to make chapters or the meeting is under 3 minutes.
                    if chapters.canMake(durationSecs: info.manifest.durationSecs, hasTranscript: model.hasTranscript), let agent = chapters.agent {
                        if chapters.isMaking(model.url) {
                            HStack { ProgressView().controlSize(.small); Text("Making chapters with \(agent.name)…") }
                        } else {
                            Button(info.manifest.chapters.isEmpty ? "Make Chapters" : "Make Chapters Again") {
                                Task { await chapters.make(meeting: model.url) }
                            }
                        }
                        if let error = chapters.lastError { Text(error).font(.callout).foregroundStyle(.red) }
                    }
                }
                Section {
                    Picker("Language", selection: Binding(get: { info.manifest.language }, set: { model.setLanguage($0) })) {
                        ForEach(TranscriptionSettings.shared.languages) { language in Text(ReadyView.languageName(language.code)).tag(language.code) }
                    }
                    if hub.isTranscribing(model.url) {
                        HStack { ProgressView().controlSize(.small); Text("Transcribing…") }
                        Button("Cancel Transcription", role: .destructive) { hub.cancelAll() }
                    } else {
                        Button("Transcribe Again") { hub.start(meeting: model.url, language: info.manifest.language) }
                            .disabled(!hub.isAvailable)
                    }
                } header: {
                    Text("Transcript")
                } footer: {
                    if !hub.isAvailable {
                        Text("Transcription is not available in this version of the app yet.")
                    } else if let error = hub.lastError {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func label(_ info: Core.MeetingInfo, _ index: Int) -> String {
        info.labels.indices.contains(index) ? info.labels[index] : "Speaker \(index + 1)"
    }
}

/// A text field that saves when Return is pressed or the field loses focus, not on every keystroke.
struct CommitField: View {
    let title: LocalizedStringKey
    let value: String
    var prompt: String?
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: prompt.map { Text($0) })
            .focused($focused)
            .onSubmit { commit(text) }
            .onChange(of: focused) { _, now in if !now && text != value { commit(text) } }
            .onChange(of: value, initial: true) { _, new in if !focused { text = new } }
    }
}
