import AppKit
import SwiftUI

/// Asks before a quit ends a recording, and holds a quit until a meeting that is being saved is on disk.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// macOS sends no notice when microphone access changes, and the user changes it in System Settings while this app is in the background, so the app re-reads it each time it comes back to the front.
    @MainActor func applicationDidBecomeActive(_ notification: Notification) {
        RecorderController.shared.refreshMicrophonePermission()
    }

    /// A quit nobody chose (Cmd-Q by accident, or the system asking an app it considers idle, as the App
    /// Intents daemon does after a shortcut) must not end a meeting unasked, as in the original.
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let controller = RecorderController.shared
        if controller.isRecording {
            let alert = NSAlert()
            alert.messageText = String(localized: "Still recording")
            alert.informativeText = String(localized: "Quitting now stops the recording and saves the meeting.")
            alert.addButton(withTitle: String(localized: "Keep recording"))
            let quit = alert.addButton(withTitle: String(localized: "Stop and quit"))
            quit.hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            controller.onSaveFinished = { NSApp.reply(toApplicationShouldTerminate: true) }
            do { try controller.stopRecording() } catch { controller.onSaveFinished = nil; return .terminateNow }
            return .terminateLater
        }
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
