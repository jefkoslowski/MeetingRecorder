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

    @Test func aStoppedTranscriptionFailsEvenWhenAnOlderTranscriptExists() {
        #expect(WaitOutcome.resolve(finished: .stopped, transcriptOnDisk: true) != .done)
    }

    @Test func aMeetingTheServiceNeverRanFailsWithoutATranscript() {
        #expect(WaitOutcome.resolve(finished: nil, transcriptOnDisk: false) != .done)
    }

    @Test func aMeetingTheServiceMovedPastIsDoneWhenItsTranscriptIsOnDisk() {
        #expect(WaitOutcome.resolve(finished: nil, transcriptOnDisk: true) == .done)
    }
}
