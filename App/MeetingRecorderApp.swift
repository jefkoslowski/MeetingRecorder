import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks before a quit ends a recording, and holds a quit until a meeting that is being saved is on disk.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// macOS sends no notice when microphone access changes, and the user changes it in System Settings while this app is in the background, so the app re-reads it each time it comes back to the front.
    @MainActor func applicationWillTerminate(_ notification: Notification) {
        TranscriptionWorker.terminateAll()
        WhisperEngine.releaseAll()
    }

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        TranscriptionHub.shared.engine = LocalTranscriptionEngine()
        TranscriptionHub.shared.afterTranscript = { await AfterTranscript.run(meeting: $0) }
        #if DEMO_MODE
        // The reminder and the updater would write to the real Application Support folder and reach the network.
        DemoDriver.shared.start()
        #else
#if !UPDATE_PROOF
        // The reminder keeps its record in the real Application Support folder; a proof copy outlives its 5 s delay and would use it up.
        SupportReminder.shared.start()
#endif
        startUpdater()
        #endif
    }

    /// Update checks run only in a release build. The install helper of an update waits (60 s) for the confirmation written a few
    /// seconds after launch before it gives up on the new version and puts the previous one back.
    @MainActor private func startUpdater() {
        let updater = Updater.shared
        updater.activity = {
            (RecorderController.shared.phase != .idle, TranscriptionHub.shared.isTranscribing || TranscriptionService.shared.isRunning)
        }
        UpdateProof.install(on: updater)
        updater.startSchedule()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { updater.confirmLaunch() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { updater.reportRollbackIfAny() } }
    }

    @MainActor func applicationDidBecomeActive(_ notification: Notification) {
        RecorderController.shared.refreshMicrophonePermission()
        ChaptersService.shared.refresh()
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
        if TranscriptionService.shared.isRunning, !TranscriptionCommandLine.requested {
            let alert = NSAlert()
            alert.messageText = String(localized: "Still transcribing")
            alert.informativeText = String(localized: "Quitting now stops the transcription. The meeting stays saved, and you can transcribe it again.")
            alert.addButton(withTitle: String(localized: "Keep transcribing"))
            alert.addButton(withTitle: String(localized: "Quit")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let hub = TranscriptionHub.shared
        if hub.isTranscribing {
            let alert = NSAlert()
            alert.messageText = String(localized: "Still transcribing")
            alert.informativeText = String(localized: "The audio is already saved. The transcript is not finished yet.")
            alert.addButton(withTitle: String(localized: "Keep open"))
            alert.addButton(withTitle: String(localized: "Quit when done"))
            alert.addButton(withTitle: String(localized: "Cancel transcription")).hasDestructiveAction = true
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                LibraryWindows.shared.open.forEach { $0.orderOut(nil) }
            case .alertThirdButtonReturn:
                hub.cancelAll()
            default:
                return .terminateCancel
            }
            hub.whenIdle { [controller] in
                if controller.phase == .saving { controller.onSaveFinished = { NSApp.reply(toApplicationShouldTerminate: true) } } else { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            return .terminateLater
        }
        guard controller.phase == .saving else { return .terminateNow }
        controller.onSaveFinished = { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// A double-click on a `.meeting-recorder` file in Finder.
    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        OpenRouter.shared.pending = url
        NSApp.activate()
        if !LibraryWindows.shared.bringForward() { RecorderController.shared.showMainWindow() }
    }
}

struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let controller = RecorderController.shared

    var body: some Scene {
        // A window group so Command-N opens another window; one recording runs at a time, shared by all of them.
        WindowGroup("Meeting Recorder", id: "main") {
            LibraryWindow(controller: controller)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1_080, height: 680)
        .commands {
            MeetingCommands()
            AboutCommand()
            SupportCommand()
            UpdateCommand()
            CommandMenu("Recording") {
                Button("Start Recording") { controller.start() }
                    .keyboardShortcut("r", modifiers: .command).disabled(controller.phase != .idle)
                Button(controller.phase == .paused ? "Resume Recording" : "Pause Recording") { controller.togglePause() }
                    .keyboardShortcut("p", modifiers: [.control, .command]).disabled(!controller.isRecording)
                Button("Stop Recording") { controller.stop() }
                    .keyboardShortcut(".", modifiers: .command).disabled(!controller.isRecording)
                Button("Discard Recording…", role: .destructive) { controller.showMainWindow(); DiscardRequest.shared.asking = true }
                    .disabled(!controller.isRecording)
                Divider()
                Button("Import Audio…") { Self.chooseAudio() }
                    .keyboardShortcut("i", modifiers: .command).disabled(controller.phase != .idle || TranscriptionService.shared.isRunning)
                Divider()
                // Cmd-M stays Minimize; the panel has its own shortcut.
                Button(controller.compactVisible ? "Hide Compact Panel" : "Show Compact Panel") { controller.compactVisible.toggle() }
                    .keyboardShortcut("j", modifiers: [.control, .command])
            }
        }

        // A window rather than the standard panel, so the buttons below the credit (Licenses…, Support…, Check for Updates…) have a place.
        Window("About Meeting Recorder", id: "about") {
            AboutView().windowMinimizeBehavior(.disabled)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        Window("Support Meeting Recorder", id: "support") {
            SupportView(pix: SupportOffer.pix).windowMinimizeBehavior(.disabled)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
        }

        MenuBarExtra {
            MenuBarContent(controller: controller)
        } label: {
            MenuBarLabel(controller: controller)
        }
        .menuBarExtraStyle(.menu)
    }
}

extension MeetingRecorderApp {
    /// The Import Audio command: a file panel, then the same import sheet as a drop.
    @MainActor static func chooseAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie] + ["ogg", "opus", "oga"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose audio to import. It is copied into a new meeting and transcribed on this Mac.")
        guard panel.runModal() == .OK else { return }
        NSApp.activate()
        TranscriptionService.shared.pendingImports.append(contentsOf: panel.urls)
    }
}

/// Replaces the app menu's standard About panel with the About window.
struct AboutCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Meeting Recorder") { openWindow(id: "about") }
        }
    }
}

/// Check for Updates… in the app menu, under About. A build from source has no update address, so it has no item.
struct UpdateCommand: Commands {
    @Bindable private var updater = Updater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isConfigured {
                Button("Check for Updates…") { Task { await updater.checkNow() } }
                    .disabled(updater.isBusy)
            }
        }
    }
}
