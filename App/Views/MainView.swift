import SwiftUI
import UniformTypeIdentifiers

/// The recorder in the detail column: ready, recording or saving. One recording runs at a time, so every
/// window shows the same state; only the window in front raises the app-wide alerts.
struct RecorderPane: View {
    @Bindable var controller: RecorderController
    @State private var showOnboarding = false
    @Environment(\.controlActiveState) private var active

    private var isFront: Bool { active == .key }
    @Bindable private var transcription = TranscriptionService.shared
    /// The file the import sheet is about; the rest wait in `transcription.pendingImports`.
    @State private var importing: URL?
    @State private var dropTargeted = false

    private let notes = NotesStore.shared

    var body: some View {
        HStack(spacing: 0) {
            Group {
                switch controller.phase {
                case .idle where transcription.showing: TranscriptionProgressView(service: transcription)
                case .idle: ReadyView(controller: controller)
                case .recording, .paused: RecordingView(controller: controller)
                case .saving: ProgressView("Saving…").controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 380)
            if notes.isOpen {
                Divider()
                NotesPanel(store: notes).frame(minWidth: 280, idealWidth: 400, maxWidth: 560)
            }
        }
        .toolbar {
            ToolbarItem {
                Button { notes.toggle() } label: { Label("Meeting Notes", systemImage: notes.isOpen ? "note.text.badge.plus" : "note.text") }
                    .help(notes.isOpen ? "Close the meeting notes" : "Open meeting notes beside the recorder")
            }
        }
        .navigationTitle("New Recording")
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
        .sheet(item: $importing) { url in
            ImportSheet(url: url) { language, speakers in
                importing = nil
                transcription.importFile(url, language: language, speakers: speakers)
            } onCancel: { importing = nil; nextImport() }
        }
        .sheet(isPresented: $showOnboarding) { OnboardingView(controller: controller) }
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

private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
            .background(.thinMaterial.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .overlay { Label("Drop audio to import it", systemImage: "square.and.arrow.down").font(.title2) }
            .padding(12).allowsHitTesting(false)
    }
}
