import SwiftUI

/// The Settings window. Other parts of the app add their own tabs here.
struct SettingsView: View {
    var body: some View {
        TabView {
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
