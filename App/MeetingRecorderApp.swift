import AppKit
import SwiftUI

/// Holds a quit until a meeting that is being saved is on disk.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Coming back from System Settings is the only moment macOS tells the app its microphone access changed.
    @MainActor func applicationDidBecomeActive(_ notification: Notification) {
        RecorderController.shared.refreshMicrophonePermission()
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let controller = RecorderController.shared
        guard controller.phase == .saving else { return .terminateNow }
        controller.onSaveFinished = { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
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
                    .keyboardShortcut("p", modifiers: [.control, .command]).disabled(!controller.isRecording)
                Button("Stop Recording") { controller.stop() }
                    .keyboardShortcut(".", modifiers: .command).disabled(!controller.isRecording)
                Divider()
                // Cmd-M stays Minimize; the panel has its own shortcut.
                Button(controller.compactVisible ? "Hide Compact Panel" : "Show Compact Panel") { controller.compactVisible.toggle() }
                    .keyboardShortcut("j", modifiers: [.control, .command])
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
