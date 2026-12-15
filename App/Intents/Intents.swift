import AppIntents
import AudioEncoder
import Foundation
import UniformTypeIdentifiers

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

/// What an intent says when it cannot give a meeting.
enum MeetingIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noMeetings, notRecording, nothingSaved, noTranscription, unreadableFile(String), transcriptionFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noMeetings: "There are no meetings yet."
        case .notRecording: "There is no recording in progress to wait for."
        case .nothingSaved: "The recording ended without saving a meeting."
        case .noTranscription: "Transcription is not available in this version of the app yet."
        case .unreadableFile(let why): "The file could not be imported: \(why)"
        case .transcriptionFailed(let why): "The meeting was saved, but it was not transcribed: \(why)"
        }
    }
}

private func folderFile(_ url: URL) -> IntentFile {
    IntentFile(fileURL: url, filename: url.lastPathComponent, type: .folder)
}

struct GetLastMeetingFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Last Meeting Folder"
    static let description = IntentDescription("Returns the folder of the newest meeting.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let root = RecorderController.meetingsRoot
        let rows = await Task.detached { Core.library(root: root) }.value
        guard let newest = rows.first else { throw MeetingIntentError.noMeetings }
        return .result(value: folderFile(newest.url))
    }
}

struct WaitForMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Wait for Meeting"
    static let description = IntentDescription("Waits for the recording in progress to be saved and transcribed, then returns its folder.")
    @Parameter(title: "Return when the audio is saved", description: "Return as soon as the audio is saved, without waiting for the transcript.", default: false)
    var audioOnly: Bool

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let controller = RecorderController.shared
        guard controller.phase != .idle else { throw MeetingIntentError.notRecording }
        let before = controller.lastSaved
        while controller.phase != .idle { try await Task.sleep(for: .milliseconds(200)) }
        guard let folder = controller.lastSaved, folder != before else { throw MeetingIntentError.nothingSaved }
        if !audioOnly {
            // The recorder starts the transcription as it saves, before the phase turns idle, so it is already there.
            do { try await TranscriptionService.shared.waitUntilDone(folder) } catch {
                throw MeetingIntentError.transcriptionFailed(error.localizedDescription)
            }
        }
        return .result(value: folderFile(folder))
    }
}

struct TranscribeFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Transcribe File"
    static let description = IntentDescription("Imports an audio file as a meeting, transcribes it and returns the meeting folder.")
    @Parameter(title: "File", supportedContentTypes: [.audio, .movie]) var file: IntentFile

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let hub = TranscriptionHub.shared
        guard hub.isAvailable else { throw MeetingIntentError.noTranscription }
        let name = file.filename
        let source = file.fileURL
        let data = file.data
        let root = RecorderController.meetingsRoot
        let folder: URL = try await Task.detached(priority: .userInitiated) {
            try Self.importFile(named: name, at: source, data: data, into: root)
        }.value
        LibraryModel.shared.reload()
        hub.start(meeting: folder, language: "auto")
        await hub.waitUntilDone(folder)
        return .result(value: folderFile(folder))
    }

    /// Converts the audio into a meeting folder: the manifest says where it came from.
    private static func importFile(named name: String, at source: URL?, data: Data, into root: URL) throws -> URL {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var input = source ?? temp.appendingPathComponent(name)
        if source == nil { try data.write(to: input) }
        // Delivered files can sit behind a security scope; a copy keeps the converter's reads simple.
        let scoped = input.startAccessingSecurityScopedResource()
        defer { if scoped { input.stopAccessingSecurityScopedResource() } }
        let copy = temp.appendingPathComponent("input." + (input.pathExtension.isEmpty ? "audio" : input.pathExtension))
        try FileManager.default.copyItem(at: input, to: copy)
        input = copy
        let converted = temp.appendingPathComponent("audio.m4a")
        let seconds: Double
        do { seconds = try AudioEncoder.convertToMono(input: input, output: converted) } catch {
            throw MeetingIntentError.unreadableFile(error.localizedDescription)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        switch Core.importPrepare(root: root, fileName: name, durationSecs: Int(seconds.rounded())) {
        case .failure(let error):
            throw MeetingIntentError.unreadableFile(error.localizedDescription)
        case .success(let plan):
            do { try FileManager.default.moveItem(at: converted, to: URL(fileURLWithPath: plan.staging).appendingPathComponent("audio.m4a")) } catch {
                try? FileManager.default.removeItem(atPath: plan.staging)
                throw MeetingIntentError.unreadableFile(error.localizedDescription)
            }
            guard let done = Core.finishImport(plan) else {
                try? FileManager.default.removeItem(atPath: plan.staging)
                throw MeetingIntentError.unreadableFile(String(localized: "The meeting folder could not be completed."))
            }
            return done
        }
    }
}

struct MeetingRecorderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingIntent(), phrases: ["Start recording in \(.applicationName)"], shortTitle: "Start Recording", systemImageName: "record.circle")
        AppShortcut(intent: PauseRecordingIntent(), phrases: ["Pause recording in \(.applicationName)"], shortTitle: "Pause or Resume", systemImageName: "pause.circle")
        AppShortcut(intent: StopRecordingIntent(), phrases: ["Stop recording in \(.applicationName)"], shortTitle: "Stop Recording", systemImageName: "stop.circle")
        AppShortcut(intent: WaitForMeetingIntent(), phrases: ["Wait for the meeting in \(.applicationName)"], shortTitle: "Wait for Meeting", systemImageName: "hourglass")
        AppShortcut(intent: GetLastMeetingFolderIntent(), phrases: ["Get the last meeting folder from \(.applicationName)"], shortTitle: "Get Last Meeting Folder", systemImageName: "folder")
        AppShortcut(intent: TranscribeFileIntent(), phrases: ["Transcribe a file with \(.applicationName)"], shortTitle: "Transcribe File", systemImageName: "waveform.badge.mic")
        AppShortcut(intent: ToggleCompactPanelIntent(), phrases: ["Toggle compact panel in \(.applicationName)"], shortTitle: "Compact Panel", systemImageName: "rectangle.compress.vertical")
    }
}
