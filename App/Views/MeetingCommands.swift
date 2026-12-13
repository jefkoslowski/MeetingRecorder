import SwiftUI

/// Menu commands for the meeting in the window in front.
struct MeetingCommands: Commands {
    @FocusedValue(\.meetingActions) private var actions

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Copy Transcript") { actions?.copyTranscript() }
                .keyboardShortcut("c", modifiers: [.shift, .command])
                .disabled(actions?.hasTranscript != true)
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Transcript") { actions?.find() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(actions?.hasMeeting != true)
            Button("Find Next") { actions?.findNext() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(actions?.hasMeeting != true)
            Button("Find Previous") { actions?.findPrevious() }
                .keyboardShortcut("g", modifiers: [.shift, .command])
                .disabled(actions?.hasMeeting != true)
        }
        CommandGroup(after: .sidebar) {
            Button("Toggle Inspector") { actions?.toggleInspector() }
                .keyboardShortcut("i", modifiers: [.option, .command])
                .disabled(actions?.hasMeeting != true)
        }
        CommandGroup(after: .newItem) {
            Button("Save Selection as New Meeting…") { actions?.saveSelection() }
                .keyboardShortcut("s", modifiers: [.shift, .command])
                .disabled(actions?.hasSelection != true)
            Button("Show in Finder") { actions?.showInFinder() }
                .keyboardShortcut("r", modifiers: [.shift, .command])
                .disabled(actions?.hasMeeting != true)
        }
        CommandGroup(after: .newItem) {
            Button("New Meeting Notes") { NotesStore.shared.openNew() }
                .keyboardShortcut("n", modifiers: [.option, .command])
            Button("Open Meeting Notes…") { NotesStore.shared.chooseFile() }
                .keyboardShortcut("o", modifiers: [.option, .command])
            // Not arrow keys: Cmd, Option and Ctrl with arrows move the cursor in text or resize the window, so the shortcuts are the bracket keys.
            Button("Next Paragraph") { NotesStore.shared.jump(forward: true) }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!NotesStore.shared.isOpen)
            Button("Previous Paragraph") { NotesStore.shared.jump(forward: false) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!NotesStore.shared.isOpen)
        }
        CommandMenu("Playback") {
            Button(actions?.isPlaying == true ? "Pause" : "Play") { actions?.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(actions?.hasMeeting != true)
        }
    }
}
