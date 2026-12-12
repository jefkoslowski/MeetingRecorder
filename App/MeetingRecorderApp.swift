import SwiftUI

@main
struct MeetingRecorderApp: App {
    private let controller = RecorderController.shared

    var body: some Scene {
        Window("Meeting Recorder", id: "main") {
            MainView(controller: controller)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 480, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Recording") {
                Button("Start Recording") { controller.start() }
                    .keyboardShortcut("r", modifiers: .command).disabled(controller.phase != .idle)
                Button(controller.phase == .paused ? "Resume Recording" : "Pause Recording") { controller.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!controller.isRecording)
                Button("Stop Recording") { controller.stop() }
                    .keyboardShortcut(".", modifiers: .command).disabled(!controller.isRecording)
                Divider()
                // Cmd-M stays Minimize; the panel has its own shortcut.
                Button(controller.compactVisible ? "Hide Compact Panel" : "Show Compact Panel") { controller.compactVisible.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
            }
        }

        MenuBarExtra {
            MenuBarContent(controller: controller)
        } label: {
            MenuBarLabel(controller: controller)
        }
        .menuBarExtraStyle(.window)
    }
}
