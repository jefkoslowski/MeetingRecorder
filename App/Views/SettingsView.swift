import SwiftUI

/// The Settings window. Other parts of the app add their own tabs here.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Transcription", systemImage: "text.bubble") { TranscriptionSettingsView() }
            Tab("Actions", systemImage: "bolt.horizontal.circle") { ActionsSettings() }
            Tab("Chapters", systemImage: "list.bullet.indent") { ChaptersSettings() }
        }
        .scenePadding()
        .frame(width: 560, height: 520)
    }
}

/// Which coding agent makes chapters. It runs with every tool off.
private struct ChaptersSettings: View {
    @Bindable private var service = ChaptersService.shared

    var body: some View {
        Form {
            Section {
                if service.agents.isEmpty {
                    Text("No supported coding agent was found. Install Claude Code or Codex to make chapters.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Coding agent", selection: Binding(get: { service.agent?.id ?? "" }, set: { service.preferredID = $0 })) {
                        ForEach(service.agents) { Text($0.name).tag($0.id) }
                    }
                }
            } header: {
                Text("Chapters")
            } footer: {
                Text("After a transcript is done, meetings of 3 minutes or longer are divided into chapters by your coding agent. It runs with every tool turned off and only reads the transcript. Without an agent, the chapters control does not appear.")
            }
        }
        .formStyle(.grouped)
        .onAppear { service.refresh() }
    }
}

private struct ActionsSettings: View {
    private let store = ActionsStore.shared
    @State private var selection: String?
    @State private var shortcuts: [String] = []
    @State private var confirmingRemoval = false

    private var selected: Core.Action? { store.actions.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(selection: $selection) {
                ForEach(store.actions) { action in
                    HStack {
                        Label(action.name, systemImage: action.kind == .shortcut ? "square.stack.3d.up" : "terminal")
                        Spacer()
                        if action.auto { Text("After each transcript").font(.caption).foregroundStyle(.secondary) }
                        if action.start { Text("Start view").font(.caption).foregroundStyle(.secondary) }
                    }
                    .tag(action.id)
                }
                .onMove { from, to in
                    var list = store.actions
                    list.move(fromOffsets: from, toOffset: to)
                    store.replace(list)
                }
            }
            .frame(height: 150)
            .overlay {
                if store.actions.isEmpty {
                    ContentUnavailableView("No actions", systemImage: "bolt.horizontal.circle",
                                           description: Text("An action is a Shortcut from your library or a shell script that runs on a meeting."))
                }
            }
            HStack {
                Menu {
                    Section("Shortcut") {
                        if shortcuts.isEmpty { Text("No shortcuts in your library") }
                        ForEach(shortcuts, id: \.self) { name in Button(name) { add(.shortcut, name: name, target: name) } }
                    }
                    Divider()
                    Button("Shell Script") { add(.script, name: String(localized: "New script"), target: "echo \"$MEETING_TITLE\"") }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .menuIndicator(.visible).fixedSize()
                Button(role: .destructive) { confirmingRemoval = true } label: { Label("Remove", systemImage: "minus") }
                    .disabled(selected == nil)
                Spacer()
            }
            if let action = selected {
                Divider()
                ActionEditor(action: action, shortcuts: shortcuts) { update($0) }
                    .id(action.id)
            } else {
                Spacer()
            }
        }
        .padding()
        .task { shortcuts = await Task.detached { Core.shortcutNames() }.value }
        .confirmationDialog("Remove this action?", isPresented: $confirmingRemoval, presenting: selected) { action in
            Button("Remove", role: .destructive) { remove(action) }
        } message: { action in
            Text("“\(action.name)” stops appearing in the Actions menu. Your Shortcut or script is not deleted.")
        }
    }

    private func add(_ kind: Core.Action.Kind, name: String, target: String) {
        let action = Core.Action(id: UUID().uuidString, name: name, kind: kind, target: target, auto: false, start: false)
        store.replace(store.actions + [action])
        selection = action.id
    }

    private func update(_ action: Core.Action) {
        store.replace(store.actions.map { $0.id == action.id ? action : $0 })
    }

    private func remove(_ action: Core.Action) {
        store.replace(store.actions.filter { $0.id != action.id })
        selection = nil
    }
}

private struct ActionEditor: View {
    @State var action: Core.Action
    let shortcuts: [String]
    let onChange: (Core.Action) -> Void

    var body: some View {
        Form {
            TextField("Name", text: $action.name)
            switch action.kind {
            case .shortcut:
                Picker("Shortcut", selection: $action.target) {
                    if !shortcuts.contains(action.target) { Text(action.target).tag(action.target) }
                    ForEach(shortcuts, id: \.self) { Text($0).tag($0) }
                }
            case .script:
                LabeledContent("Script") {
                    TextEditor(text: $action.target)
                        .font(.system(.callout, design: .monospaced))
                        .frame(height: 80)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                }
                Text("Runs in the meeting folder, which is also $1. MEETING_AUDIO, MEETING_DATE, MEETING_DIR, MEETING_DURATION, MEETING_LANGUAGE, MEETING_MANIFEST, MEETING_SPEAKERS, MEETING_STARTED_AT, MEETING_TITLE and MEETING_TRANSCRIPT describe the meeting. The last line it prints is shown; a link in it gets an Open button.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Run after each transcript", isOn: $action.auto)
            Toggle("Show on start view", isOn: $action.start)
        }
        .formStyle(.columns)
        .onChange(of: action) { _, new in onChange(new) }
    }
}

/// Settings: which engine transcribes, its model, and the languages.
struct TranscriptionSettingsView: View {
    @Bindable private var settings = TranscriptionSettings.shared
    private let models = ModelManager.shared
    @State private var newLanguage = ""
    @State private var unknownLanguage = false

    var body: some View {
        Form {
            Section {
                Picker("Engine", selection: $settings.engine) {
                    Text("Whisper large-v3-turbo").tag(Core.EngineKind.whisper)
                    Text("Apple speech recognition").tag(Core.EngineKind.apple)
                    Text("NVIDIA Parakeet v3").tag(Core.EngineKind.parakeet)
                }
                Text(explanation(settings.engine)).font(.callout).foregroundStyle(.secondary)
            } header: { Text("Transcription") }

            Section("Models") {
                Picker("Whisper model", selection: $settings.whisperModel) {
                    ForEach(Core.whisperModels) { model in
                        Text("\(model.name) (\(model.sizeMB) MB)").tag(model.name)
                    }
                }
                ModelRow(title: "Whisper \(settings.whisperModel)", engine: .whisper)
                ModelRow(title: "Parakeet TDT 0.6B v3", engine: .parakeet)
                LabeledContent("Apple speech recognition") { Text("Language assets come from macOS").foregroundStyle(.secondary) }
            }

            Section {
                ForEach(settings.languages.filter { !Core.languages().map(\.code).contains($0.code) }) { language in
                    LabeledContent(language.label) {
                        Button("Remove", role: .destructive) { settings.removeLanguage(language.code) }.buttonStyle(.link)
                    }
                }
                HStack {
                    TextField("Language to add", text: $newLanguage, prompt: Text("Code or name, such as th or Thai"))
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newLanguage.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if unknownLanguage { Text("Whisper does not know that language.").font(.callout).foregroundStyle(.orange) }
            } header: { Text("Languages") } footer: {
                Text("The picker has the built-in languages. Any language Whisper knows can be added.")
            }

            Section("Which engine transcribes which language") {
                LanguageSupport(languages: settings.languages.filter { $0.code != "auto" })
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 640)
        .task { await models.refresh() }
    }

    private func add() {
        let name = newLanguage.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        unknownLanguage = !settings.addLanguage(name)
        if !unknownLanguage { newLanguage = "" }
    }

    private func explanation(_ engine: Core.EngineKind) -> LocalizedStringKey {
        switch engine {
        case .whisper: "Most accurate and the widest language list. Runs on the GPU. One-time model download."
        case .apple: "Built into macOS. No model to download here, only the language assets the system keeps."
        case .parakeet: "Fast, on the Neural Engine. 25 European languages, detected automatically."
        }
    }
}

private struct ModelRow: View {
    var title: LocalizedStringKey
    var engine: Core.EngineKind
    private let models = ModelManager.shared

    var body: some View {
        LabeledContent(title) {
            switch models.status(of: engine, language: "auto") {
            case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .missing: Button("Download") { models.download(engine, language: "auto") }
            case .downloading(let fraction):
                HStack {
                    if let fraction { ProgressView(value: fraction).frame(width: 120) } else { ProgressView().controlSize(.small) }
                    Button("Cancel", role: .cancel) { models.cancel(engine) }
                }
            case .failed(let why):
                VStack(alignment: .trailing) {
                    Text(why).font(.caption).foregroundStyle(.orange)
                    Button("Try again") { models.download(engine, language: "auto") }
                }
            }
        }
    }
}

/// A grid of the picker's languages against the three engines.
private struct LanguageSupport: View {
    var languages: [Core.Language]
    private let models = ModelManager.shared
    private let settings = TranscriptionSettings.shared

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Language").bold()
                Text("Whisper").bold()
                Text("Apple").bold()
                Text("Parakeet").bold()
            }
            ForEach(languages) { language in
                GridRow {
                    Text(Locale.current.localizedString(forLanguageCode: language.code)?.localizedCapitalized ?? language.label)
                    mark(whisper(language.code), language: language.label, engine: "Whisper")
                    mark(models.appleSupported.contains(language.code), language: language.label, engine: "Apple", note: models.appleInstalled.contains(language.code) ? nil : String(localized: "Assets download on first use"))
                    mark(Core.supports(.parakeet, language: language.code), language: language.label, engine: "Parakeet")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func whisper(_ code: String) -> Bool {
        guard let model = settings.whisperModelInfo else { return Core.supports(.whisper, language: code) }
        return Core.supports(.whisper, language: code) && (!model.englishOnly || code == "en")
    }

    @ViewBuilder private func mark(_ supported: Bool, language: String, engine: String, note: String? = nil) -> some View {
        if supported {
            Image(systemName: "checkmark").foregroundStyle(.green)
                .accessibilityLabel(Text("\(engine) transcribes \(language)"))
                .help(note ?? "")
        } else {
            Image(systemName: "minus").foregroundStyle(.secondary)
                .accessibilityLabel(Text("\(engine) does not transcribe \(language)"))
        }
    }
}
