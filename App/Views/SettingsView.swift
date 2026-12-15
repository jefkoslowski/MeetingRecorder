import SwiftUI

/// The Settings window. Each pane has its own size, so the window follows the selected pane; the pane is remembered.
struct SettingsView: View {
    @AppStorage("settingsPane") private var pane = "transcription"

    var body: some View {
        TabView(selection: $pane) {
            Tab("Transcription", systemImage: "text.bubble", value: "transcription") {
                TranscriptionSettingsView().frame(width: 560, height: 680)
            }
            Tab("Actions", systemImage: "bolt.horizontal.circle", value: "actions") {
                ActionsSettings().frame(width: 560, height: 560)
            }
            Tab("Chapters", systemImage: "list.bullet.indent", value: "chapters") {
                ChaptersSettings().frame(width: 560, height: 300)
            }
            Tab("Updates", systemImage: "arrow.triangle.2.circlepath", value: "updates") {
                UpdatesSettings().frame(width: 560, height: 260)
            }
        }
    }
}

/// A download size as the system writes it: 1.6 GB, 650 MB.
enum ModelSize {
    static func text(megabytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(megabytes) * 1_000_000, countStyle: .file)
    }
}

/// The switch for automatic update checks, on by default. A build from source has no update address, so it shows why the switch does nothing.
private struct UpdatesSettings: View {
    @Bindable private var updater = Updater.shared
    @AppStorage(Updater.automaticKey) private var automatic = true

    var body: some View {
        Form {
            Section {
                Toggle("Check for updates automatically", isOn: $automatic)
                    .disabled(!updater.isConfigured)
                    .onChange(of: automatic) { _, on in if on { Task { await updater.checkAutomatically() } } }
                LabeledContent("Status") { Text(updater.isConfigured ? updater.statusLine : String(localized: "Built from source")).foregroundStyle(.secondary) }
                if updater.isConfigured {
                    Button("Check for Updates…") { Task { await updater.checkNow() } }
                        .disabled(updater.isBusy)
                }
            } footer: {
                Text(updater.isConfigured
                     ? "Meeting Recorder checks GitHub for a newer version shortly after it starts and then every 24 hours while it is open. It sends nothing about you, checks the update's signature before installing, and never installs during a recording or a transcription."
                     : "This copy was built from source, so it never looks for updates. Release builds from GitHub do.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Whether chapters are made after each transcript, and the model that makes them. The model runs on this Mac.
private struct ChaptersSettings: View {
    @Bindable private var service = ChaptersService.shared
    @AppStorage(ChaptersService.automaticKey) private var automatic = true
    @State private var confirmingRemoval = false

    private var modelSize: String { ModelSize.text(megabytes: Int(Core.chaptersModel.sizeBytes / 1_000_000)) }

    var body: some View {
        Form {
            Section {
                Toggle("Make chapters after each transcript", isOn: $automatic)
                LabeledContent("Model") {
                    Text(verbatim: "\(Core.chaptersModel.name), \(modelSize)").foregroundStyle(.secondary)
                }
                if let reason = service.unavailableReason {
                    Text(reason).foregroundStyle(.secondary)
                }
                switch service.modelState {
                case .downloading(let fraction):
                    HStack {
                        ProgressView(value: fraction).accessibilityLabel("Downloading the chapters model")
                        Button("Cancel") { service.cancelDownload() }
                    }
                case .missing, .failed:
                    if service.hasEnoughMemory { Button("Download the model (\(modelSize))") { service.startDownload() } }
                case .ready:
                    Button("Remove the model", role: .destructive) { confirmingRemoval = true }
                }
            } footer: {
                Text("Meetings of 3 minutes or longer are divided into chapters by a small language model that runs only on this Mac. Making chapters never uses the network, and the transcript is never sent anywhere. The inspector's Make Chapters button works whether this is on or off.")
            }
        }
        .formStyle(.grouped)
        .onAppear { service.refresh() }
        .confirmationDialog("Remove the chapters model?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { service.removeModel() }
        } message: {
            Text("The file is deleted from this Mac. Chapters can be made again after you download it again.")
        }
    }
}

private struct ActionsSettings: View {
    private let store = ActionsStore.shared
    @State private var selection: String?
    @State private var shortcuts: [String] = []
    @State private var confirmingRemoval = false

    private var selected: Core.Action? { store.actions.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            actionList
                .frame(height: 150)
                .padding([.horizontal, .top], 20)
            Group {
                if let action = selected {
                    ActionEditor(action: action, shortcuts: shortcuts) { update($0) }
                        .id(action.id)
                } else {
                    ContentUnavailableView("No Action Selected", systemImage: "bolt.horizontal.circle",
                                           description: Text("Select an action to edit it, or add one with the plus button."))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .task { shortcuts = await Task.detached { Core.shortcutNames() }.value }
        .confirmationDialog("Remove this action?", isPresented: $confirmingRemoval, presenting: selected) { action in
            Button("Remove", role: .destructive) { remove(action) }
        } message: { action in
            Text("“\(action.name)” stops appearing in the Actions menu. Your Shortcut or script is not deleted.")
        }
    }

    private var actionList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(store.actions) { action in
                    HStack {
                        Label(action.name, systemImage: action.kind == .shortcut ? "square.stack.3d.up" : "terminal")
                        Spacer()
                        if action.auto { Text("After each transcript").font(.caption).foregroundStyle(.secondary) }
                        if action.start { Text("Start view").font(.caption).foregroundStyle(.secondary) }
                    }
                    .tag(action.id)
                    // Dragging is not the only way to reorder: VoiceOver gets the same moves, and so do the buttons below.
                    .accessibilityAction(named: "Move up") { move(action, by: -1) }
                    .accessibilityAction(named: "Move down") { move(action, by: 1) }
                }
                .onMove { from, to in
                    var list = store.actions
                    list.move(fromOffsets: from, toOffset: to)
                    store.replace(list)
                }
            }
            .listStyle(.plain)
            .overlay {
                if store.actions.isEmpty {
                    Text("No actions").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack(spacing: 0) {
                Menu {
                    Section("Shortcut") {
                        if shortcuts.isEmpty { Text("No shortcuts in your library") }
                        ForEach(shortcuts, id: \.self) { name in Button(name) { add(.shortcut, name: name, target: name) } }
                    }
                    Divider()
                    Button("Shell Script") { add(.script, name: String(localized: "New script"), target: "echo \"$MEETING_TITLE\"") }
                } label: {
                    Image(systemName: "plus").frame(width: 28, height: 22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Add action")
                Divider().frame(height: 14)
                Button { confirmingRemoval = true } label: { Image(systemName: "minus").frame(width: 28, height: 22) }
                    .buttonStyle(.borderless)
                    .disabled(selected == nil)
                    .accessibilityLabel("Remove action")
                Divider().frame(height: 14)
                Button { if let selected { move(selected, by: -1) } } label: { Image(systemName: "chevron.up").frame(width: 28, height: 22) }
                    .buttonStyle(.borderless)
                    .disabled(selected == nil || store.actions.first?.id == selection)
                    .accessibilityLabel("Move action up")
                    .help("Move the action up")
                Button { if let selected { move(selected, by: 1) } } label: { Image(systemName: "chevron.down").frame(width: 28, height: 22) }
                    .buttonStyle(.borderless)
                    .disabled(selected == nil || store.actions.last?.id == selection)
                    .accessibilityLabel("Move action down")
                    .help("Move the action down")
                Spacer()
            }
            .padding(.horizontal, 4).padding(.vertical, 3)
            .background(.bar)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }

    private func move(_ action: Core.Action, by step: Int) {
        var list = store.actions
        guard let from = list.firstIndex(where: { $0.id == action.id }), list.indices.contains(from + step) else { return }
        list.swapAt(from, from + step)
        store.replace(list)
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

    private static let variables = ["MEETING_AUDIO", "MEETING_DATE", "MEETING_DIR", "MEETING_DURATION", "MEETING_LANGUAGE", "MEETING_MANIFEST", "MEETING_SPEAKERS", "MEETING_STARTED_AT", "MEETING_TITLE", "MEETING_TRANSCRIPT"]

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $action.name)
                switch action.kind {
                case .shortcut:
                    Picker("Shortcut", selection: $action.target) {
                        if !shortcuts.contains(action.target) { Text(action.target).tag(action.target) }
                        ForEach(shortcuts, id: \.self) { Text($0).tag($0) }
                    }
                case .script:
                    TextEditor(text: $action.target)
                        .font(.system(.callout, design: .monospaced))
                        .frame(height: 70)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Script")
                }
            } footer: {
                if action.kind == .script {
                    Text("Runs in the meeting folder, which is also $1. The last line it prints is shown; a link in it gets an Open button.")
                }
            }
            Section {
                Toggle("Run after each transcript", isOn: $action.auto)
                Toggle("Show on start view", isOn: $action.start)
            }
            if action.kind == .script {
                Section {
                    DisclosureGroup("Environment variables") {
                        Text(Self.variables.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .formStyle(.grouped)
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
                    Text("Whisper").tag(Core.EngineKind.whisper)
                    Text("Apple speech recognition").tag(Core.EngineKind.apple)
                    Text("NVIDIA Parakeet v3").tag(Core.EngineKind.parakeet)
                }
            } footer: { Text(explanation(settings.engine)) }

            Section("Models") {
                ModelRow(title: "Whisper", detail: nil, engine: .whisper) {
                    Picker("Whisper model", selection: $settings.whisperModel) {
                        ForEach(Core.whisperModels) { model in
                            Text("\(model.name) (\(ModelSize.text(megabytes: model.sizeMB)))").tag(model.name)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
                ModelRow(title: "Parakeet v3", detail: "Parakeet TDT 0.6B · \(ModelSize.text(megabytes: models.sizeMB(of: .parakeet) ?? 0))", engine: .parakeet) { EmptyView() }
                LabeledContent("Apple speech recognition") { Text("Language assets come from macOS").foregroundStyle(.secondary) }
            }

            Section {
                ForEach(settings.languages.filter { !Core.languages().map(\.code).contains($0.code) }) { language in
                    LabeledContent(language.label) {
                        Button("Remove", role: .destructive) { settings.removeLanguage(language.code) }.buttonStyle(.link)
                            .accessibilityLabel(Text("Remove \(language.label)"))
                    }
                }
                HStack {
                    TextField("Language to add", text: $newLanguage, prompt: Text("Code or name, such as th or Thai"))
                        .labelsHidden()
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

private struct ModelRow<Accessory: View>: View {
    var title: String
    var detail: String?
    var engine: Core.EngineKind
    @ViewBuilder var accessory: Accessory
    private let models = ModelManager.shared

    var body: some View {
        LabeledContent {
            HStack(spacing: 12) {
                accessory
                status
            }
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }

    @ViewBuilder private var status: some View {
        switch models.status(of: engine, language: "auto") {
        case .ready: Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing: Button("Download") { models.download(engine, language: "auto") }.accessibilityLabel(Text("Download \(title)"))
        case .downloading(let fraction):
            HStack {
                if let fraction { ProgressView(value: fraction).frame(width: 120) } else { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { models.cancel(engine) }.accessibilityLabel(Text("Cancel download of \(title)"))
            }
        case .failed(let why):
            VStack(alignment: .trailing) {
                Text(why).font(.caption).foregroundStyle(.orange)
                Button("Try again") { models.download(engine, language: "auto") }.accessibilityLabel(Text("Try downloading \(title) again"))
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
