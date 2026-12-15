import Foundation
import Testing

/// Intent: Wait for Meeting returns only when the meeting was transcribed, and otherwise fails with a message
/// instead of returning a folder without a transcript.
@Suite struct WaitOutcomeTests {
    @Test func aFinishedMeetingIsDone() {
        #expect(WaitOutcome.resolve(finished: .finished, transcriptOnDisk: true) == .done)
    }

    @Test func aFailedTranscriptionFailsWithItsOwnMessage() {
        #expect(WaitOutcome.resolve(finished: .failed("No audio"), transcriptOnDisk: false) == .failed("No audio"))
    }

    @Test func aStoppedTranscriptionFailsWithAMessageEvenWhenAnOlderTranscriptExists() {
        guard case .failed(let message) = WaitOutcome.resolve(finished: .stopped, transcriptOnDisk: true) else {
            Issue.record("a stopped run is not done"); return
        }
        #expect(!message.isEmpty)
    }

    @Test func aMeetingNeverRunAndWithoutATranscriptFailsWithAMessage() {
        guard case .failed(let message) = WaitOutcome.resolve(finished: nil, transcriptOnDisk: false) else {
            Issue.record("a meeting never run is not done"); return
        }
        #expect(!message.isEmpty)
    }

    @Test func aMeetingNeverRunIsDoneWhenItsTranscriptIsOnDisk() {
        #expect(WaitOutcome.resolve(finished: nil, transcriptOnDisk: true) == .done)
    }
}

/// Intent: a recording's Wait for Meeting waits through chapters and actions, and what a window does to the
/// service's state (dismissing the finished transcript, starting another meeting) never changes a run's outcome.
/// Lets a run's body name its own task, which exists only after the body is written.
@MainActor final class TaskBox { var task: Task<Void, Never>? }

@MainActor @Suite struct RunLedgerTests {
    let folder = URL(fileURLWithPath: "/tmp/ledger-a/202612151507 Weekly")
    let other = URL(fileURLWithPath: "/tmp/ledger-b/202612151530 Review")

    @Test func waitingReturnsOnlyAfterTheRunHasFinished() async {
        let ledger = RunLedger()
        var steps: [String] = []
        let box = TaskBox()
        let run = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            steps.append("actions done")
            ledger.finish(folder, .finished, task: box.task)
        }
        box.task = run
        ledger.begin(folder, task: run)
        let outcome = await ledger.wait(for: folder)
        #expect(steps == ["actions done"])
        #expect(outcome == .done)
    }

    @Test func aFinishedRunStaysDoneForALateWaiter() async {
        let ledger = RunLedger()
        let run = Task {}
        ledger.begin(folder, task: run)
        ledger.finish(folder, .finished, task: run)
        #expect(await ledger.wait(for: folder) == .done)
    }

    @Test func aRunThatFailedWhileAnotherMeetingStartedStillReportsItsOwnFailure() async {
        let ledger = RunLedger()
        let firstBox = TaskBox(), secondBox = TaskBox()
        let first = Task { @MainActor in try? await Task.sleep(for: .milliseconds(50)); ledger.finish(folder, .failed("No audio"), task: firstBox.task) }
        firstBox.task = first
        ledger.begin(folder, task: first)
        let second = Task { @MainActor in ledger.finish(other, .finished, task: secondBox.task) }
        secondBox.task = second
        ledger.begin(other, task: second)
        #expect(await ledger.wait(for: folder) == .failed("No audio"))
        #expect(await ledger.wait(for: other) == .done)
    }

    @Test func aRunReplacedOnTheSameFolderCannotEndTheNewerRunEarly() async {
        let ledger = RunLedger()
        let older = Task {}
        ledger.begin(folder, task: older)
        let newerBox = TaskBox()
        let newer = Task { @MainActor in try? await Task.sleep(for: .milliseconds(50)); ledger.finish(folder, .failed("No audio"), task: newerBox.task) }
        newerBox.task = newer
        ledger.begin(folder, task: newer)
        ledger.finish(folder, .finished, task: older)
        #expect(await ledger.wait(for: folder) == .failed("No audio"))
    }

    @Test func aMeetingWithNoAudioReportsThatMessage() async {
        let ledger = RunLedger()
        ledger.finish(folder, .failed("This meeting has no audio to transcribe."), task: nil)
        #expect(await ledger.wait(for: folder) == .failed("This meeting has no audio to transcribe."))
    }

    @Test func aFolderReachedThroughALinkIsTheSameMeeting() async throws {
        let real = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: link) }
        let ledger = RunLedger()
        let run = Task {}
        ledger.begin(real, task: run)
        ledger.finish(real, .finished, task: run)
        #expect(await ledger.wait(for: link) == .done)
    }
}

/// Intent: Transcribe File runs chapters and actions once per transcription, and not for one that was stopped or failed.
@MainActor @Suite struct HubAfterTranscriptTests {
    struct Engine: TranscriptionEngine {
        var result: Result<Void, Error>
        /// Waits to be stopped, then returns as a finished transcription would.
        var waitsForStop = false
        func transcribe(meeting: URL, language: String) async throws {
            if waitsForStop { try? await Task.sleep(for: .seconds(30)) }
            try result.get()
        }
    }

    let meeting = URL(fileURLWithPath: "/tmp/hub/202612151507 Weekly")

    private func run(_ result: Result<Void, Error>, cancel: Bool = false) async -> Int {
        let hub = TranscriptionHub()
        var count = 0
        hub.engine = Engine(result: result, waitsForStop: cancel)
        hub.afterTranscript = { _ in count += 1 }
        hub.start(meeting: meeting, language: "auto")
        if cancel { hub.cancelAll() }
        await hub.waitUntilDone(meeting)
        return count
    }

    @Test func aTranscriptionIsFollowedByExactlyOneRun() async {
        #expect(await run(.success(())) == 1)
    }

    @Test func aFailedTranscriptionIsNotFollowedByARun() async {
        struct Boom: Error {}
        #expect(await run(.failure(Boom())) == 0)
    }

    @Test func aTranscriptionStoppedAfterItsTranscriptWasWrittenIsNotFollowedByARun() async {
        #expect(await run(.success(()), cancel: true) == 0)
    }

    @Test func aStoppedTranscriptionIsNotFollowedByARun() async {
        #expect(await run(.failure(CancellationError())) == 0)
    }
}
