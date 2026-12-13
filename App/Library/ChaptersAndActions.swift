import AppKit
import Foundation
import Observation

/// Makes a meeting's chapters with the coding agent the user chose. The agent runs with every tool off
/// (see `core/src/agent.rs`), so a transcript cannot make it do anything but answer. With no agent
/// installed, or a meeting under three minutes, there is nothing to offer and the interface leaves the control out.
@MainActor @Observable
final class ChaptersService {
    static let shared = ChaptersService()
    private static let key = "chaptersAgent"

    private(set) var agents: [Core.Agent] = []
    private(set) var making: Set<URL> = []
    private(set) var lastError: String?

    /// The id of the agent the user picked in Settings; the first installed one until they pick.
    var preferredID: String? {
        didSet { UserDefaults.standard.set(preferredID, forKey: Self.key) }
    }

    init() {
        preferredID = UserDefaults.standard.string(forKey: Self.key)
        refresh()
    }

    var agent: Core.Agent? { agents.first { $0.id == preferredID } ?? agents.first }

    /// An agent can be installed while the app runs, so this is read again whenever the app comes to the front.
    func refresh() { agents = Core.installedAgents() }

    func isMaking(_ meeting: URL) -> Bool { making.contains(meeting.standardizedFileURL) }

    /// Whether the chapters control is offered for this meeting.
    func canMake(durationSecs: Int, hasTranscript: Bool) -> Bool {
        agent != nil && hasTranscript && Core.chaptersEligible(durationSecs: durationSecs)
    }

    /// Makes the chapters, saves them in the meeting and returns whether they were made.
    @discardableResult
    func make(meeting: URL) async -> Bool {
        let key = meeting.standardizedFileURL
        guard let agent, !making.contains(key) else { return false }
        making.insert(key)
        lastError = nil
        let result = await Task.detached(priority: .utility) { Core.makeChapters(of: key, with: agent) }.value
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
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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

/// What follows a finished transcription: chapters when an agent can make them, then the automatic actions,
/// so those see the chapters.
enum AfterTranscript {
    @MainActor
    static func run(meeting: URL) async {
        let chapters = ChaptersService.shared
        let hasTranscript = FileManager.default.fileExists(atPath: meeting.appendingPathComponent("transcript.md").path)
        guard hasTranscript else { return }
        let duration = Core.openMeeting(meeting)?.manifest.durationSecs ?? 0
        if chapters.canMake(durationSecs: duration, hasTranscript: true) { await chapters.make(meeting: meeting) }
        await ActionsStore.shared.runAutomatic(on: meeting)
    }
}
