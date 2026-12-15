import AppKit
import Foundation
import Observation

/// What the user wants their own side called, remembered for new meetings.
enum Profile {
    private static let key = "yourName"
    static var yourName: String? {
        get { UserDefaults.standard.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue?.trimmingCharacters(in: .whitespaces), forKey: key) }
    }
}

/// Anything that can turn a meeting's audio into `transcript.md` without a progress view, as App Intents ask. The
/// library's own Transcribe goes through `TranscriptionService`, which reports its progress.
protocol TranscriptionEngine: Sendable {
    func transcribe(meeting: URL, language: String) async throws
}

/// Which meetings are being transcribed, so closing a window or quitting can ask first.
@MainActor @Observable
final class TranscriptionHub {
    static let shared = TranscriptionHub()

    var engine: (any TranscriptionEngine)?
    /// What runs once a transcript is written. The one place it runs for Shortcuts, so the engine must not repeat it.
    var afterTranscript: @MainActor (URL) async -> Void = { await AfterTranscript.run(meeting: $0) }
    private(set) var running: [URL: Task<Void, Never>] = [:]
    private(set) var lastError: String?
    private var idleWaiters: [() -> Void] = []

    var isAvailable: Bool { engine != nil }
    var isTranscribing: Bool { !running.isEmpty }
    func isTranscribing(_ meeting: URL) -> Bool { running[meeting.standardizedFileURL] != nil }

    func start(meeting: URL, language: String) {
        let key = meeting.standardizedFileURL
        guard let engine, running[key] == nil else { return }
        lastError = nil
        running[key] = Task { [weak self] in
            do {
                try await engine.transcribe(meeting: key, language: language)
                if !Task.isCancelled, let self { await self.afterTranscript(key) }
            } catch is CancellationError {} catch {
                self?.lastError = error.localizedDescription
            }
            self?.finished(key)
        }
    }

    /// Returns once the meeting's transcription (and what follows it) is done; at once when none runs.
    func waitUntilDone(_ meeting: URL) async { await running[meeting.standardizedFileURL]?.value }

    /// Stops every transcription. The audio stays in the meeting folder.
    func cancelAll() { running.values.forEach { $0.cancel() } }

    /// Calls `body` once nothing is being transcribed (at once when nothing is).
    func whenIdle(_ body: @escaping () -> Void) {
        if running.isEmpty { body() } else { idleWaiters.append(body) }
    }

    private func finished(_ key: URL) {
        running[key] = nil
        guard running.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0() }
    }
}

/// Hands a meeting opened from outside the window (Finder, Spotlight) to a library window.
@MainActor @Observable
final class OpenRouter {
    static let shared = OpenRouter()
    var pending: URL?
}

/// The library windows, so the menu bar item and the compact panel bring one forward instead of opening another.
@MainActor
final class LibraryWindows {
    static let shared = LibraryWindows()
    private var windows: [WeakWindow] = []
    private struct WeakWindow { weak var window: NSWindow? }

    func register(_ window: NSWindow) {
        windows.removeAll { $0.window == nil }
        if !windows.contains(where: { $0.window === window }) { windows.append(WeakWindow(window: window)) }
    }

    var open: [NSWindow] { windows.compactMap(\.window).filter { $0.isVisible || $0.isMiniaturized } }

    @discardableResult
    func bringForward() -> Bool {
        guard let window = open.first else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}
