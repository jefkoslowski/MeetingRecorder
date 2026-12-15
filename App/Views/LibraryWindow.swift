import AppKit
import CoreSpotlight
import SwiftUI

enum Destination: Hashable {
    case recorder
    /// A meeting folder's path.
    case meeting(String)
}

/// What the menu bar commands act on in the window in front.
struct MeetingActions {
    var hasMeeting: Bool
    var hasTranscript: Bool
    var hasSelection: Bool
    var isPlaying: Bool
    var togglePlay: () -> Void
    var copyTranscript: () -> Void
    var showInFinder: () -> Void
    var saveSelection: () -> Void
    var find: () -> Void
    var findNext: () -> Void
    var findPrevious: () -> Void
    var toggleInspector: () -> Void
}

struct MeetingActionsKey: FocusedValueKey { typealias Value = MeetingActions }
extension FocusedValues {
    var meetingActions: MeetingActions? {
        get { self[MeetingActionsKey.self] }
        set { self[MeetingActionsKey.self] = newValue }
    }
}

/// The main window, in the style of Voice Memos: the library in a sidebar, the meeting in the detail and an inspector.
struct LibraryWindow: View {
    @Bindable var controller: RecorderController
    private let library = LibraryModel.shared
    private let router = OpenRouter.shared
    private let hub = TranscriptionHub.shared

    @State private var destination: Destination?
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var model: MeetingModel?
    @State private var selection: ClosedRange<Double>?
    @State private var saveName = ""
    @State private var askingName = false
    @State private var saving = false
    @State private var saveError: String?
    @AppStorage("inspectorShown") private var inspectorShown = true
    @State private var returnMonitor: Any?
    /// The newest saved meeting this window has already opened, so a save is followed once.
    @State private var followedSave: URL?
    private let transcription = TranscriptionService.shared
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(controller: controller, library: library, destination: $destination)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            detail
                .toolbar { windowToolbar }
        }
        .frame(minWidth: minimumWidth, minHeight: 520)
        .background(WindowHook(controller: controller))
        .focusedSceneValue(\.meetingActions, actions)
        .onChange(of: destination) { _, new in open(new) }
        .onChange(of: library.generation) { model?.reload(); dropGoneMeeting() }
        .modifier(RecorderPresentations(controller: controller))
        // A recording opens in the window in front; Stop then selects the new meeting, and a Discard returns to the empty detail.
        .onChange(of: controller.phase) { old, new in
            if old == .idle, new == .recording, activeState == .key || destination == nil { destination = .recorder }
            if new == .idle, destination == .recorder { followSave(); if destination == .recorder { destination = nil } }
        }
        .onChange(of: controller.lastSaved) { followSave() }
        // An imported file gets its own meeting page, where the transcription shows.
        .onChange(of: transcription.folder) { _, folder in
            if let folder, transcription.isRunning, activeState != .inactive { destination = .meeting(folder.path) }
        }
        .onChange(of: router.pending) { _, url in takePending(url) }
        // Notes opened from the File menu appear beside the recorder, so the window in front shows it.
        .onChange(of: NotesStore.shared.openCount) { if activeState == .key { destination = controller.phase == .idle ? nil : .recorder } }
        .onChange(of: activeState) { _, _ in takePending(router.pending) }
        .onAppear {
            followedSave = controller.lastSaved
            if controller.phase != .idle, destination == nil { destination = .recorder }
            takePending(router.pending)
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String { destination = .meeting(id) }
        }
        .sheet(isPresented: $askingName) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Save as new meeting").font(.headline)
                Form {
                    Section {
                        TextField("Name", text: $saveName).onSubmit {
                            guard !saveName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            askingName = false; saveSelection()
                        }
                    } footer: {
                        Text("The selected part is copied, with its transcript and chapters. The original meeting stays as it is.")
                    }
                }
                .formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { askingName = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { askingName = false; saveSelection() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20).frame(width: 420)
        }
        .alert("The copy could not be saved", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
        .alert("Something went wrong", isPresented: Binding(get: { model?.errorMessage != nil }, set: { if !$0 { model?.errorMessage = nil } })) {
            Button("OK") { model?.errorMessage = nil }
        } message: { Text(model?.errorMessage ?? "") }
    }

    /// The window can be as narrow as the panes that are open allow: the sidebar and inspector at their usual widths (the
    /// split view lays them out at those before it narrows them) and the transcript's own minimum, never under 720.
    private var minimumWidth: CGFloat {
        var width: CGFloat = columns == .detailOnly ? 0 : 260
        if case .meeting = destination {
            width += MeetingDetailView.transcriptMinWidth + (inspectorShown ? 300 : 0)
        } else {
            width += 380
        }
        return max(width, 720)
    }

    @ViewBuilder
    private var detail: some View {
        switch destination {
        case .none, .recorder:
            RecorderPane(controller: controller)
        case .meeting:
            if let model {
                MeetingDetailView(model: model, inspectorShown: $inspectorShown, selection: $selection) { askForName() }
                    .searchable(text: Bindable(model).findQuery, prompt: Text("Find in transcript"))
                    .searchFocused($searchFocused)
                    .onSubmit(of: .search) { step(forward: true) }
                    .inspector(isPresented: $inspectorShown) {
                        InspectorView(model: model) { destination = .meeting($0.path) }
                            .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
                    }
                    .onAppear { installReturnMonitor() }
                    .onDisappear { removeReturnMonitor() }
            }
        }
    }

    /// One toolbar for the whole window, so the fixed spacer sits between Record and the page's own controls; toolbars
    /// declared by the detail views are placed by the system and did not honour it. Items that cannot act now are
    /// disabled, never removed, so the bar keeps its shape.
    @ToolbarContentBuilder
    private var windowToolbar: some ToolbarContent {
        ToolbarItem { RecordButton(controller: controller, part: .record) }
        ToolbarItem { RecordButton(controller: controller, part: .options) }
        if destination == .recorder || destination == nil {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button { NotesStore.shared.toggle() } label: {
                    Label(NotesStore.shared.isOpen ? "Close Meeting Notes" : "Open Meeting Notes", systemImage: NotesStore.shared.isOpen ? "note.text.badge.plus" : "note.text")
                }
                .help(NotesStore.shared.isOpen ? "Close the meeting notes" : "Open meeting notes beside the recorder")
            }
        } else if let model {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                HStack(spacing: 0) {
                ShareLink(item: model.transcriptURL) { Label("Share", systemImage: "square.and.arrow.up") }
                    .help("Share the transcript")
                    .disabled(!model.hasTranscript)
                ActionsMenu(model: model)
                Button { inspectorShown.toggle() } label: { Label(inspectorShown ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.trailing") }
                    .help("Show or hide the inspector")
                }
            }
        }
    }

    // MARK: Actions

    private var actions: MeetingActions {
        MeetingActions(
            hasMeeting: model != nil && destination != .recorder,
            hasTranscript: model?.hasTranscript == true,
            hasSelection: selection != nil,
            isPlaying: model?.player.isPlaying == true,
            togglePlay: { model?.player.toggle() },
            copyTranscript: { model?.copyTranscript() },
            showInFinder: { if let url = model?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } },
            saveSelection: { askForName() },
            find: { searchFocused = true },
            findNext: { step(forward: true) },
            findPrevious: { step(forward: false) },
            toggleInspector: { inspectorShown.toggle() }
        )
    }

    private func open(_ destination: Destination?) {
        selection = nil
        guard case .meeting(let path) = destination else {
            model?.player.pause()
            if destination == nil || destination == .recorder { model = nil }
            return
        }
        if model?.url.path == path { return }
        model?.player.pause()
        model = MeetingModel(url: URL(fileURLWithPath: path, isDirectory: true))
    }

    private func takePending(_ url: URL?) {
        // Only the key window takes it, so one opened file does not land in every window.
        guard let url, activeState == .key else { return }
        router.pending = nil
        guard let info = Core.openMeeting(url) else { return }
        destination = .meeting(info.dir)
    }

    /// Opens the meeting a recording just became, in the window that showed the recording or is in front.
    private func followSave() {
        guard let saved = controller.lastSaved, saved != followedSave else { return }
        guard destination == .recorder || activeState == .key else { return }
        followedSave = saved
        destination = .meeting(saved.path)
    }

    private func dropGoneMeeting() {
        if model?.unreadable == true, case .meeting = destination { destination = nil }
    }

    private func step(forward: Bool) {
        guard let model, model.matches.isEmpty == false else { return }
        model.stepMatch(forward: forward)
    }

    private func askForName() {
        guard let model, let range = selection else { return }
        saveName = String(localized: "\(model.title) (selected)")
        _ = range
        askingName = true
    }

    private func saveSelection() {
        guard let model, let range = selection, !saving else { return }
        let name = saveName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        saving = true
        let source = model.url
        Task {
            let result = await MeetingTrimmer.save(meeting: source, from: range.lowerBound, to: range.upperBound, title: name)
            saving = false
            switch result {
            case .success(let folder):
                self.selection = nil
                library.reload()
                destination = .meeting(folder.path)
            case .failure(let error):
                saveError = error.localizedDescription
            }
        }
    }

    /// Shift-Return in the find field goes to the previous match; the search field itself handles Return.
    private func installReturnMonitor() {
        guard returnMonitor == nil else { return }
        returnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 36, event.modifierFlags.contains(.shift),
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
                  event.window?.isKeyWindow == true, let model, !model.findQuery.isEmpty, model.editingTurn == nil
            else { return event }
            MainActor.assumeIsolated { step(forward: false) }
            return nil
        }
    }

    private func removeReturnMonitor() {
        if let returnMonitor { NSEvent.removeMonitor(returnMonitor) }
        returnMonitor = nil
    }
}

private struct Sidebar: View {
    let controller: RecorderController
    let library: LibraryModel
    @Binding var destination: Destination?
    private let transcription = TranscriptionService.shared

    var body: some View {
        List(selection: $destination) {
            if controller.phase != .idle {
                Section {
                    Label {
                        switch controller.phase {
                        case .saving: Text("Saving…")
                        case .paused: Text("Paused \(controller.clock)").monospacedDigit()
                        default: Text("Recording \(controller.clock)").monospacedDigit()
                        }
                    } icon: {
                        switch controller.phase {
                        case .saving: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary)
                        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
                        // Red on the selection's accent color is hard to see; the selected row keeps the system's own color.
                        default: Image(systemName: "record.circle.fill").foregroundStyle(destination == .recorder ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                        }
                    }
                    .tag(Destination.recorder)
                }
            }
            if library.rows.isEmpty {
                Section { Text("No meetings yet").foregroundStyle(.secondary) }
            }
            ForEach(library.days) { day in
                Section(Self.title(of: day)) {
                    ForEach(day.rows) { row in
                        MeetingRow(row: row, transcribing: transcription.isTranscribing(row.url))
                            .tag(Destination.meeting(row.path))
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Meeting Recorder")
    }

    private static func title(of day: LibraryModel.Day) -> String {
        guard let date = day.date else { return day.id }
        if Calendar.current.isDateInToday(date) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

private struct MeetingRow: View {
    let row: Core.LibraryRow
    let transcribing: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if transcribing {
                ProgressView().controlSize(.small).help("Transcribing")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(transcribing ? Text("Transcribing") : Text(""))
    }

    private var subtitle: String {
        let time = Date(timeIntervalSince1970: TimeInterval(row.startedAt)).formatted(date: .omitted, time: .shortened)
        return row.durationSecs > 0 ? "\(time) · \(Core.formatElapsed(row.durationSecs))" : time
    }
}

/// The Actions menu of a meeting: what is done with the transcript and the folder, then the user's own actions.
struct ActionsMenu: View {
    let model: MeetingModel
    private let store = ActionsStore.shared

    var body: some View {
        Menu {
            Button("Copy Transcript") { model.copyTranscript() }
                .disabled(!model.hasTranscript)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.url.path, forType: .string)
            }
            Divider()
            ForEach(store.actions) { action in
                Button { Task { await store.run(action, on: model.url) } } label: {
                    Label(action.name, systemImage: action.kind == .shortcut ? "square.stack.3d.up" : "terminal")
                }
            }
            if store.actions.isEmpty {
                Text("No actions yet")
            }
            Divider()
            SettingsLink { Text("Edit Actions…") }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .help("Copy, reveal or run an action on this meeting")
    }
}
