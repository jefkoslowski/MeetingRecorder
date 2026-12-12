import SwiftUI

struct MainView: View {
    @Bindable var controller: RecorderController
    @State private var showOnboarding = false

    var body: some View {
        Group {
            switch controller.phase {
            case .idle: ReadyView(controller: controller)
            case .recording, .paused: RecordingView(controller: controller)
            case .saving: ProgressView("Saving…").controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 460, minHeight: 520)
        .navigationTitle("Meeting Recorder")
        .sheet(isPresented: $showOnboarding) { OnboardingView(controller: controller) }
        .onAppear { if !controller.onboardingDone { showOnboarding = true } }
        .alert("Something went wrong", isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })) {
            Button("OK") { controller.errorMessage = nil }
        } message: { Text(controller.errorMessage ?? "") }
        .alert(
            "Unfinished recording found",
            isPresented: Binding(get: { controller.orphans.first != nil && !showOnboarding && controller.phase == .idle }, set: { _ in }),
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
