import AppKit
import AudioEncoder
import Foundation
import Observation

/// Runs the transcriptions. It lives as long as the app, not the window: closing the window does not stop one, and the
/// Mac is kept awake while one runs.
@MainActor @Observable
final class TranscriptionService {
    static let shared = TranscriptionService()

    enum State: Equatable {
        case idle
        case running
        case finished
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var meetingName = ""
    private(set) var folder: URL?
    private(set) var stage = ""
    /// nil while a step cannot say how far it is.
    private(set) var progress: Double?
    /// Imports waiting for the sheet, one at a time.
    var pendingImports: [URL] = []

    private var task: Task<Void, Never>?
    private let ledger = RunLedger()
    private var activity: NSObjectProtocol?
    private let settings = TranscriptionSettings.shared

    var isRunning: Bool { state == .running }

    /// Transcribes a saved meeting (a recording, or an import again).
    func transcribe(folder: URL, language: String, speakers: Int = 0) {
        guard !isRunning, let sources = Core.sources(of: folder) else {
            // The failure belongs to this meeting, so its page shows it.
            if !isRunning {
                self.folder = folder
                meetingName = Self.name(of: folder)
                let message = String(localized: "This meeting has no audio to transcribe.")
                ledger.finish(folder, .failed(message), task: nil)
                fail(message)
            }
            return
        }
        start(folder: folder, name: Self.name(of: folder), sources: sources, language: language, speakers: speakers)
    }

    /// Imports an audio file as a new meeting in the meetings folder and transcribes it. `speakers` 0 is automatic.
    func importFile(_ url: URL, language: String, speakers: Int) {
        guard !isRunning else { return }
        let root = RecorderController.meetingsRoot
        meetingName = url.deletingPathExtension().lastPathComponent
        folder = nil
        begin()
        stage = String(localized: "Importing audio")
        task = Task { [weak self] in
            do {
                let copy = try await Task.detached(priority: .userInitiated) { () -> URL in
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    return try Self.makeImportFolder(from: url, root: root, language: language, speakers: speakers)
                }.value
                guard let self else { return }
                self.folder = copy
                guard let sources = Core.sources(of: copy) else { throw TranscriptionError.failed(String(localized: "The imported audio could not be found.")) }
                await self.execute(folder: copy, sources: sources, language: language, speakers: speakers)
            } catch is CancellationError {
                self?.cancelled()
            } catch {
                self?.fail(error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Returns once the meeting's transcription, chapters and automatic actions are done. Throws, with a message
    /// for the person, when it failed, was stopped, or was never started for this folder.
    func waitUntilDone(_ meeting: URL) async throws {
        if case .failed(let message) = await ledger.wait(for: meeting) { throw TranscriptionError.failed(message) }
    }

    func dismiss() {
        if !isRunning { state = .idle }
    }

    // MARK: Running

    private func start(folder: URL, name: String, sources: Core.Sources, language: String, speakers: Int) {
        meetingName = name
        self.folder = folder
        begin()
        let run = Task<Void, Never> { [weak self] in await self?.execute(folder: folder, sources: sources, language: language, speakers: speakers) }
        task = run
        ledger.begin(folder, task: run)
    }

    private func begin() {
        state = .running
        stage = String(localized: "Starting")
        progress = nil
        // The Mac stays awake while it transcribes: a long meeting would otherwise stop when the screen sleeps.
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "Transcribing a meeting")
    }

    private func end() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        task = nil
    }

    private func execute(folder: URL, sources: Core.Sources, language: String, speakers: Int) async {
        let mine = task
        let myActivity = activity
        if let mine { ledger.begin(folder, task: mine) }
        var outcome = WaitOutcome.Finished.stopped
        let engine = settings.engine
        let model = settings.whisperModelInfo
        let label = settings.modelLabel
        let report = TranscriptionReporter(
            stage: { text in Task { @MainActor in TranscriptionService.shared.stage = text } },
            progress: { value in Task { @MainActor in TranscriptionService.shared.progress = value } })
        do {
            let output = try await TranscriptionPipeline.run(sources: sources, language: language, speakers: speakers, engine: engine, model: model, report: report)
            stage = String(localized: "Saving the transcript")
            let date = Self.date(of: folder)
            if let error = Core.writeTranscript(folder: folder, json: output.json, date: date, model: label) { throw TranscriptionError.failed(error) }
            state = .finished
            progress = 1
            await AfterTranscript.run(meeting: folder)
            outcome = .finished
        } catch is CancellationError {
            state = .idle
        } catch TranscriptionError.cancelled {
            state = .idle
        } catch {
            outcome = .failed(error.localizedDescription)
            state = .failed(error.localizedDescription)
        }
        ledger.finish(folder, outcome, task: mine)
        // Another transcription may have started while chapters and actions ran; it owns the task and the wake lock now.
        if task == mine { end() } else if let myActivity { ProcessInfo.processInfo.endActivity(myActivity) }
    }

    private func cancelled() {
        state = .idle
        end()
    }

    private func fail(_ message: String) {
        state = .failed(message)
        end()
    }

    // MARK: Folders

    /// `YYYYMMDDHHMM name` as the folder is named: the start of the meeting in local time, as the original's header shows it.
    nonisolated static func date(of folder: URL) -> String {
        let name = folder.lastPathComponent
        let stamp = name.prefix(12)
        if stamp.count == 12, stamp.allSatisfy(\.isNumber) {
            let d = Array(stamp)
            return "\(String(d[0..<4]))-\(String(d[4..<6]))-\(String(d[6..<8])) \(String(d[8..<10])):\(String(d[10..<12]))"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date())
    }

    nonisolated static func name(of folder: URL) -> String {
        let name = folder.lastPathComponent
        if name.count > 13, name.prefix(12).allSatisfy(\.isNumber) { return String(name.dropFirst(13)) }
        return name
    }

    /// The folder of an imported file: manifest, and the audio streamed to AAC (`audio.m4a`) in fixed-size chunks
    /// so importing a long recording never buffers the whole decoded 48 kHz PCM track in memory.
    nonisolated private static func makeImportFolder(from url: URL, root: URL, language: String, speakers: Int) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let encoded = work.appendingPathComponent("audio.m4a")
        let seconds: Int
        if AudioLoader.opusExtensions.contains(url.pathExtension.lowercased()),
           let frames = try? AudioLoader.streamOpusToStaging(from: url, to: work.appendingPathComponent("import.raw")) {
            let raw = work.appendingPathComponent("import.raw")
            try AudioEncoder.encode(EncodeJob(input: raw.path, output: encoded.path, channels: 1, codec: .aac, bitrate: 64_000))
            seconds = frames / 48_000
        } else {
            do {
                seconds = Int(try AudioEncoder.convertToMono(input: url, output: encoded))
            } catch {
                throw AudioLoader.LoadError.unreadable(url.lastPathComponent)
            }
        }
        let title = url.deletingPathExtension().lastPathComponent
        guard let folder = Core.createImport(root: root, title: title, startedAt: Int(Date().timeIntervalSince1970), fileName: url.lastPathComponent, language: language, speakers: speakers, durationSecs: seconds) else {
            throw TranscriptionError.failed(String(localized: "The meeting folder could not be created."))
        }
        try FileManager.default.moveItem(at: encoded, to: folder.appendingPathComponent("audio.m4a"))
        return folder
    }
}
