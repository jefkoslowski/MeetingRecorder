import AppKit
import Foundation
import Observation

/// Makes a meeting's chapters with a small language model that runs on this Mac (see `core/src/chapters.rs`).
/// The model is a file the user downloads once; making chapters never uses the network. Without the model, or for a
/// meeting under three minutes, there is nothing to offer and the interface leaves the control out.
@MainActor @Observable
final class ChaptersService {
    static let shared = ChaptersService()
    /// Whether chapters are made by themselves after each transcript. On unless the user turned it off.
    static let automaticKey = "chaptersAutomatic"
    /// The model needs about this much memory beside the system; a Mac with less does not run it.
    private static let minimumMemory: UInt64 = 4 << 30

    enum ModelState: Equatable {
        case ready
        case missing
        case downloading(Double?)
        case failed(String)
    }

    private(set) var modelState: ModelState = .missing
    private(set) var making: Set<URL> = []
    private(set) var lastError: String?
    private var download: Task<Void, Never>?

    init() { refresh() }

    static var automatic: Bool { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }

    /// The file is the size the core pins, so a half-written or replaced file does not count.
    func refresh() {
        if case .downloading = modelState { return }
        let model = Core.chaptersModel
        let size = (try? FileManager.default.attributesOfItem(atPath: ModelStore.path(of: model).path)[.size] as? Int64) ?? nil
        modelState = size == model.sizeBytes ? .ready : .missing
    }

    /// Why chapters cannot be made, in one sentence; nil when they can.
    var unavailableReason: String? {
        if ProcessInfo.processInfo.physicalMemory < Self.minimumMemory {
            return String(localized: "This Mac has too little memory to run the chapters model.")
        }
        switch modelState {
        case .ready: return nil
        case .missing: return String(localized: "The chapters model is not on this Mac yet.")
        case .downloading: return String(localized: "The chapters model is downloading.")
        case .failed(let why): return String(localized: "The chapters model could not be downloaded: \(why)")
        }
    }

    var isAvailable: Bool { unavailableReason == nil }

    func isMaking(_ meeting: URL) -> Bool { making.contains(meeting.standardizedFileURL) }

    /// Whether the chapters control is offered for this meeting.
    func canMake(durationSecs: Int, hasTranscript: Bool) -> Bool {
        isAvailable && hasTranscript && Core.chaptersEligible(durationSecs: durationSecs)
    }

    func startDownload() {
        guard download == nil, !isAvailable else { return }
        modelState = .downloading(0)
        download = Task {
            do {
                try await ModelStore.download(Core.chaptersModel) { fraction in
                    Task { @MainActor in ChaptersService.shared.modelState = .downloading(fraction) }
                }
                modelState = .ready
            } catch is CancellationError {
                modelState = .missing
            } catch {
                modelState = .failed(error.localizedDescription)
            }
            download = nil
        }
    }

    func cancelDownload() { download?.cancel() }

    /// Makes the chapters, saves them in the meeting and returns whether they were made.
    @discardableResult
    func make(meeting: URL) async -> Bool {
        let key = meeting.standardizedFileURL
        guard isAvailable, !making.contains(key) else { return false }
        making.insert(key)
        lastError = nil
        let model = Core.chaptersModel
        let file = ModelStore.path(of: model)
        let result = await Task.detached(priority: .utility) { () -> Result<Void, Core.MeetingError> in
            do {
                let titler = try LlamaTitler(file: file, contextTokens: model.contextTokens)
                defer { titler.close() }
                return Core.makeChapters(of: key, titler: titler)
            } catch {
                return .failure(Core.MeetingError(message: error.localizedDescription))
            }
        }.value
        making.remove(key)
        switch result {
        case .success:
            LibraryModel.shared.reload()
            return true
        case .failure(let error):
            lastError = String(localized: "Chapters could not be made: \(error.localizedDescription)")
            return false
        }
    }
}

/// How an action ended, kept for the meeting it ran on until the user dismisses it.
struct ActionResult: Equatable {
    enum State: Equatable { case running, done(Core.ActionOutcome), failed(String) }
    var name: String
    var state: State
}

/// The user's actions (Shortcuts and scripts), and the results of running them.
@MainActor @Observable
final class ActionsStore {
    static let shared = ActionsStore()

    private(set) var actions: [Core.Action] = []
    /// Keyed by the meeting folder's path.
    private(set) var results: [String: ActionResult] = [:]
    private(set) var startResult: ActionResult?
    private let file: URL

    init(file: URL? = nil) {
        let support = AppPaths.applicationSupport
        self.file = file ?? support.appendingPathComponent("Meeting Recorder/actions.json")
        actions = Core.loadActions(from: self.file)
    }

    var menuActions: [Core.Action] { actions }
    var startActions: [Core.Action] { actions.filter(\.start) }

    func replace(_ new: [Core.Action]) {
        actions = new
        if case .failure(let error) = Core.saveActions(new, to: file) { NSLog("Actions could not be saved: %@", error.localizedDescription) }
    }

    func dismiss(_ meeting: URL) { results[meeting.path] = nil }
    func dismissStart() { startResult = nil }

    /// Runs one action on a meeting and keeps how it went. A transcript or manifest the action changed is read again.
    @discardableResult
    func run(_ action: Core.Action, on meeting: URL) async -> ActionResult.State {
        let key = meeting.path
        results[key] = ActionResult(name: action.name, state: .running)
        let before = Core.fingerprint(of: meeting)
        let result = await Task.detached(priority: .utility) { Core.runAction(action, on: meeting) }.value
        let state: ActionResult.State
        switch result {
        case .success(let outcome): state = .done(outcome)
        case .failure(let error): state = .failed(error.localizedDescription)
        }
        results[key] = ActionResult(name: action.name, state: state)
        if Core.fingerprint(of: meeting) != before { LibraryModel.shared.reload() }
        return state
    }

    /// Runs an action from the start view, where there is no meeting.
    func runFromStart(_ action: Core.Action) async {
        startResult = ActionResult(name: action.name, state: .running)
        let result = await Task.detached(priority: .utility) { Core.runFromStart(action) }.value
        switch result {
        case .success(let outcome): startResult = ActionResult(name: action.name, state: .done(outcome))
        case .failure(let error): startResult = ActionResult(name: action.name, state: .failed(error.localizedDescription))
        }
    }

    /// The actions that run by themselves once a transcript is done, one after another in the list's order.
    func runAutomatic(on meeting: URL) async {
        for action in actions where action.auto {
            if Task.isCancelled { return }
            await run(action, on: meeting)
        }
    }
}

/// What follows a finished transcription: chapters when the switch in Settings is on and the model can make them,
/// then the automatic actions, so those see the chapters.
enum AfterTranscript {
    @MainActor
    static func run(meeting: URL) async {
        let chapters = ChaptersService.shared
        let hasTranscript = FileManager.default.fileExists(atPath: meeting.appendingPathComponent("transcript.md").path)
        guard hasTranscript else { return }
        let duration = Core.openMeeting(meeting)?.manifest.durationSecs ?? 0
        if ChaptersService.automatic, chapters.canMake(durationSecs: duration, hasTranscript: true) { await chapters.make(meeting: meeting) }
        await ActionsStore.shared.runAutomatic(on: meeting)
    }
}
