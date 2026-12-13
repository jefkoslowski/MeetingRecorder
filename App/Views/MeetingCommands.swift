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
        CommandMenu("Playback") {
            Button(actions?.isPlaying == true ? "Pause" : "Play") { actions?.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(actions?.hasMeeting != true)
        }
    }
}
