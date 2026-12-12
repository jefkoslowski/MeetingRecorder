import AppIntents

struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription("Starts recording the microphone and the Mac's audio.")
    @Parameter(title: "Name") var name: String?

    @MainActor func perform() async throws -> some IntentResult {
        try RecorderController.shared.startRecording(named: name)
        return .result()
    }
}

struct PauseRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Recording"
    @MainActor func perform() async throws -> some IntentResult {
        try RecorderController.shared.pauseOrResume()
        return .result()
    }
}

struct StopRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription("Stops the recording and saves the meeting.")
    @MainActor func perform() async throws -> some IntentResult {
        try RecorderController.shared.stopRecording()
        return .result()
    }
}

struct ToggleCompactPanelIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Compact Panel"
    @MainActor func perform() async throws -> some IntentResult {
        RecorderController.shared.compactVisible.toggle()
        return .result()
    }
}

struct MeetingRecorderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingIntent(), phrases: ["Start recording in \(.applicationName)"], shortTitle: "Start Recording", systemImageName: "record.circle")
        AppShortcut(intent: PauseRecordingIntent(), phrases: ["Pause recording in \(.applicationName)"], shortTitle: "Pause or Resume", systemImageName: "pause.circle")
        AppShortcut(intent: StopRecordingIntent(), phrases: ["Stop recording in \(.applicationName)"], shortTitle: "Stop Recording", systemImageName: "stop.circle")
        AppShortcut(intent: ToggleCompactPanelIntent(), phrases: ["Toggle compact panel in \(.applicationName)"], shortTitle: "Compact Panel", systemImageName: "rectangle.compress.vertical")
    }
}
