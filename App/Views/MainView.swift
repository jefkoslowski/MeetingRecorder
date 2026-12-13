import SwiftUI

/// The recorder in the detail column: ready, recording or saving. One recording runs at a time, so every
/// window shows the same state; only the window in front raises the app-wide alerts.
struct RecorderPane: View {
    @Bindable var controller: RecorderController
    @State private var showOnboarding = false
    @Environment(\.controlActiveState) private var active

    private var isFront: Bool { active == .key }

    private let notes = NotesStore.shared

    var body: some View {
        HStack(spacing: 0) {
            Group {
                switch controller.phase {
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
}
