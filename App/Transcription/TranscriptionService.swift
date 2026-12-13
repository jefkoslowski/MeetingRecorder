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

    struct Line: Identifiable, Equatable { var id: Int; var text: String }

    private(set) var state: State = .idle
    private(set) var meetingName = ""
    private(set) var folder: URL?
    private(set) var stage = ""
    /// nil while a step cannot say how far it is.
    private(set) var progress: Double?
    private(set) var lines: [Line] = []
    /// Whether the main window shows the progress view in place of the ready view.
    var showing = false
    /// Imports waiting for the sheet, one at a time.
    var pendingImports: [URL] = []

    private var task: Task<Void, Never>?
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
                fail(String(localized: "This meeting has no audio to transcribe."))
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

    func dismiss() {
        if !isRunning { state = .idle; lines = [] }
        showing = false
    }

    // MARK: Running

    private func start(folder: URL, name: String, sources: Core.Sources, language: String, speakers: Int) {
        meetingName = name
        self.folder = folder
        begin()
        task = Task { [weak self] in await self?.execute(folder: folder, sources: sources, language: language, speakers: speakers) }
    }

    private func begin() {
        state = .running
        stage = String(localized: "Starting")
        progress = nil
        lines = []
        showing = true
        // The Mac stays awake while it transcribes: a long meeting would otherwise stop when the screen sleeps.
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "Transcribing a meeting")
    }

    private func end() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        task = nil
    }

    private func execute(folder: URL, sources: Core.Sources, language: String, speakers: Int) async {
        let engine = settings.engine
        let model = settings.whisperModelInfo
        let label = settings.modelLabel
        let report = TranscriptionReporter(
            stage: { text in Task { @MainActor in TranscriptionService.shared.stage = text } },
            progress: { value in Task { @MainActor in TranscriptionService.shared.progress = value } },
            line: { text in Task { @MainActor in TranscriptionService.shared.append(text) } })
        do {
            let output = try await TranscriptionPipeline.run(sources: sources, language: language, speakers: speakers, engine: engine, model: model, report: report)
            stage = String(localized: "Saving the transcript")
            let date = Self.date(of: folder)
            if let error = Core.writeTranscript(folder: folder, json: output.json, date: date, model: label) { throw TranscriptionError.failed(error) }
            state = .finished
            progress = 1
            await AfterTranscript.run(meeting: folder)
        } catch is CancellationError {
            cancelled()
        } catch TranscriptionError.cancelled {
            cancelled()
        } catch {
            fail(error.localizedDescription)
        }
        end()
    }

    private func append(_ text: String) { lines.append(Line(id: lines.count, text: text)) }

    private func cancelled() {
        state = .idle
        lines = []
        showing = false
        end()
    }

    private func fail(_ message: String) {
        state = .failed(message)
        showing = true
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

    /// The folder of an imported file: manifest, and the audio encoded as AAC (`audio.m4a`), as a recording's mix is.
    nonisolated private static func makeImportFolder(from url: URL, root: URL, language: String, speakers: Int) throws -> URL {
        let samples = try AudioLoader.samples(of: url, rate: 48_000)
        let seconds = samples.count / 48_000
        let title = url.deletingPathExtension().lastPathComponent
        guard let folder = Core.createImport(root: root, title: title, startedAt: Int(Date().timeIntervalSince1970), fileName: url.lastPathComponent, language: language, speakers: speakers, durationSecs: seconds) else {
            throw TranscriptionError.failed(String(localized: "The meeting folder could not be created."))
        }
        let raw = folder.appendingPathComponent(".import.raw")
        defer { try? FileManager.default.removeItem(at: raw) }
        try AudioLoader.writeStaging(samples, to: raw)
        try AudioEncoder.encode(EncodeJob(input: raw.path, output: folder.appendingPathComponent("audio.m4a").path, channels: 1, codec: .aac, bitrate: 64_000))
        return folder
    }
}
