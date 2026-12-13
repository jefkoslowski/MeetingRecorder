import SwiftUI
import UniformTypeIdentifiers

/// The detail column when no meeting is open: the recording while one runs (with the notes beside it), else a prompt to
/// record. Meeting notes open beside either.
struct RecorderPane: View {
    @Bindable var controller: RecorderController
    private let notes = NotesStore.shared

    var body: some View {
        HStack(spacing: 0) {
            Group {
                switch controller.phase {
                case .recording, .paused, .saving: RecordingView(controller: controller)
                case .idle: IdlePane(controller: controller)
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            if notes.isOpen {
                Divider()
                NotesPanel(store: notes).frame(minWidth: 280, idealWidth: 400, maxWidth: 560)
            }
        }
        .navigationTitle(LocalizedStringKey(controller.phase != .idle ? "Recording" : "Meeting Recorder"))
        .toolbar {
            ToolbarItem {
                Button { notes.toggle() } label: { Label("Meeting Notes", systemImage: notes.isOpen ? "note.text.badge.plus" : "note.text") }
                    .help(notes.isOpen ? "Close the meeting notes" : "Open meeting notes beside the recorder")
            }
        }
    }
}

/// Nothing selected and nothing recording: the system's empty state, with the way to record and the user's start actions.
private struct IdlePane: View {
    @Bindable var controller: RecorderController
    private let store = ActionsStore.shared

    var body: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("No Meeting Selected", systemImage: "waveform")
            } description: {
                Text("Choose a meeting in the sidebar, or record a new one. You can also drop audio here to import it.")
            } actions: {
                Button { controller.start() } label: { Label("Record", systemImage: "record.circle") }
                    .buttonStyle(.bordered).controlSize(.large)
                if !store.startActions.isEmpty {
                    Menu("Actions") {
                        ForEach(store.startActions) { action in
                            Button { Task { await store.runFromStart(action) } } label: {
                                Label(action.name, systemImage: action.kind == .shortcut ? "square.stack.3d.up" : "terminal")
                            }
                            .disabled(store.startResult?.state == .running)
                        }
                    }
                    .controlSize(.large)
                }
            }
            if let result = store.startResult {
                ActionResultStrip(result: result) { store.dismissStart() }.padding()
            }
        }
    }
}

/// The recorder's window-wide presentations: dropped and imported audio, the welcome sheet, errors, a recording found
/// after a crash, and the confirmation before a recording is discarded. Only the window in front raises an alert.
struct RecorderPresentations: ViewModifier {
    @Bindable var controller: RecorderController
    @State private var showOnboarding = false
    @Environment(\.controlActiveState) private var active
    @Bindable private var transcription = TranscriptionService.shared
    @Bindable private var discard = DiscardRequest.shared
    /// The file the import sheet is about; the rest wait in `transcription.pendingImports`.
    @State private var importing: URL?
    /// The choice made in the import sheet; the import starts once the sheet has gone, so it does not race the progress sheet.
    @State private var confirmed: (url: URL, language: String, speakers: Int)?
    @State private var dropTargeted = false

    /// A window shows an alert only while it is in front, so that one alert does not appear in every window.
    /// A sheet leaves its window active, but an alert makes it inactive, so a window whose alert is up stays front by `alertUp`.
    private var isFront: Bool { active != .inactive || alertUp }
    @State private var alertUp = false

    /// True while any alert of this modifier has something to say; the alert's own window may then be the one that is inactive.
    private var alerting: Bool {
        (discard.asking && controller.isRecording) || controller.errorMessage != nil || importFailure != nil
            || (controller.orphans.first != nil && !showOnboarding && controller.phase == .idle)
    }

    /// A failure with no meeting folder to show it on: the import could not even start.
    private var importFailure: String? {
        guard transcription.folder == nil, case .failed(let message) = transcription.state else { return nil }
        return message
    }

    func body(content: Content) -> some View {
        content
            .overlay { if dropTargeted { DropHint() } }
            .dropDestination(for: URL.self) { urls, _ in
                guard controller.phase == .idle else { return false }
                let audio = urls.filter(Self.isAudio)
                guard !audio.isEmpty else { return false }
                transcription.pendingImports.append(contentsOf: audio)
                nextImport()
                return true
            } isTargeted: { dropTargeted = $0 }
            .onChange(of: transcription.pendingImports) { nextImport() }
            .onChange(of: alerting && active != .inactive) { _, raised in if raised { alertUp = true } }
            .onChange(of: alerting) { _, now in if !now { alertUp = false } }
            .onChange(of: controller.isRecording) { _, recording in if !recording { discard.asking = false } }
            .sheet(item: $importing, onDismiss: {
                guard let choice = confirmed else { return }
                confirmed = nil
                transcription.importFile(choice.url, language: choice.language, speakers: choice.speakers)
            }) { url in
                ImportSheet(url: url) { language, speakers in
                    confirmed = (url, language, speakers)
                    importing = nil
                } onCancel: { importing = nil; nextImport() }
            }
            // An import has no meeting page until its folder exists, so its progress, and its failure, show here.
            .sheet(isPresented: Binding(get: { isFront && transcription.isRunning && transcription.folder == nil }, set: { _ in })) {
                ImportProgress(service: transcription)
            }
            .alert("The audio could not be imported", isPresented: Binding(get: { isFront && importFailure != nil }, set: { if !$0 { transcription.dismiss() } })) {
                Button("OK") { transcription.dismiss() }
            } message: { Text(importFailure ?? "") }
            .sheet(isPresented: $showOnboarding, onDismiss: { controller.releaseInputsIfIdle() }) { OnboardingView(controller: controller) }
            .onAppear { if !controller.onboardingDone { showOnboarding = true } }
            .alert("Something went wrong", isPresented: Binding(get: { controller.errorMessage != nil && isFront }, set: { if !$0 { controller.errorMessage = nil } })) {
                Button("OK") { controller.errorMessage = nil }
            } message: { Text(controller.errorMessage ?? "") }
            .alert(
                "Unfinished recording found",
                isPresented: Binding(get: { controller.orphans.first != nil && !showOnboarding && controller.phase == .idle && isFront }, set: { _ in }),
                presenting: controller.orphans.first
            ) { record in
                Button("Save") { controller.saveOrphan(record) }
                // Without a cancel-role button macOS adds its own OK to the alert.
                Button("Later", role: .cancel) { controller.postponeOrphan(record) }
                Button("Discard", role: .destructive) { controller.discardOrphan(record) }
            } message: { record in
                Text("“\(record.title)” was interrupted after \(Core.formatElapsed(controller.duration(of: record))). Save what was recorded?")
            }
            .alert("Discard this recording?", isPresented: Binding(get: { discard.asking && controller.isRecording && isFront }, set: { if !$0 { discard.asking = false } })) {
                Button("Discard", role: .destructive) { controller.discard() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The audio recorded so far will be deleted. This cannot be undone.")
            }
    }

    private func nextImport() {
        guard importing == nil, !transcription.isRunning, !transcription.pendingImports.isEmpty else { return }
        importing = transcription.pendingImports.removeFirst()
    }

    /// Anything AVFoundation reads, and Ogg Opus.
    static func isAudio(_ url: URL) -> Bool {
        if AudioLoader.opusExtensions.contains(url.pathExtension.lowercased()) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct ImportProgress: View {
    var service: TranscriptionService

    var body: some View {
        VStack(spacing: 16) {
            Text(service.meetingName).font(.headline).lineLimit(1).truncationMode(.middle)
            VStack(spacing: 8) {
                Text(service.stage).foregroundStyle(.secondary)
                if let progress = service.progress {
                    ProgressView(value: progress)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            Button("Cancel", role: .cancel) { service.cancel() }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(width: 340)
        .interactiveDismissDisabled()
    }
}

private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
            .background(.thinMaterial.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .overlay { Label("Drop audio to import it", systemImage: "square.and.arrow.down").font(.title2) }
            .padding(12).allowsHitTesting(false)
    }
}
