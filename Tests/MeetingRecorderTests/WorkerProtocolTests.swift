import Foundation
import Testing

// Intent: keep app memory under 300 MB by running heavy transcription and model work
// in a short-lived child worker so the kernel reclaims all Metal, Core ML, Neural Engine,
// and deferred-reclaim malloc pages as soon as transcription ends.

private final class CollectedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var items: [WorkerEvent] = []
    func append(_ event: WorkerEvent) { lock.withLock { items.append(event) } }
}

@Suite("Transcription worker protocol and runner")
struct WorkerProtocolTests {
    @Test func lineBufferHandlesSplitChunksAndCRLF() {
        var buffer = LineBuffer()
        #expect(buffer.append(Data("first".utf8)) == [])
        #expect(buffer.append(Data(" line\r\nsecond\npar".utf8)) == ["first line", "second"])
        #expect(buffer.append(Data("tial".utf8)) == [])
        #expect(buffer.finish() == "partial")
        #expect(buffer.finish() == nil)
    }

    @Test func workerRequestAndEventsRoundTripAsNDJSON() throws {
        let request = WorkerRequest(
            source: .call(mic: "/tmp/mic.m4a", computer: "/tmp/computer.m4a"),
            language: "pt",
            speakers: 0,
            engine: "whisper",
            modelName: "large-v3-turbo"
        )
        let encodedRequest = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(WorkerRequest.self, from: encodedRequest) == request)

        let events: [WorkerEvent] = [
            .stage("Finding speakers"),
            .progress(nil),
            .progress(0.45),
            .line("You: Hello."),
            .output(json: #"{"segments":[],"language":"pt","duration_secs":12}"#, language: "pt"),
            .failure("Something failed"),
        ]
        for event in events {
            let lineData = try #require(WorkerEvent.encodeLine(event))
            #expect(lineData.last == 0x0A)
            let text = String(decoding: lineData.dropLast(), as: UTF8.self)
            #expect(WorkerEvent.decodeLine(text) == event)
        }
    }

    @Test func runnerStreamsEventsAndCleansUpRegistryWhenChildExits() async throws {
        let events = CollectedEvents()
        let registry = WorkerProcessRegistry()
        let stageLine = String(decoding: try #require(WorkerEvent.encodeLine(.stage("Transcribing"))), as: UTF8.self).trimmingCharacters(in: .newlines)
        let progressLine = String(decoding: try #require(WorkerEvent.encodeLine(.progress(0.5))), as: UTF8.self).trimmingCharacters(in: .newlines)
        let lineEvent = String(decoding: try #require(WorkerEvent.encodeLine(.line("You: Hi"))), as: UTF8.self).trimmingCharacters(in: .newlines)
        let outputLine = String(decoding: try #require(WorkerEvent.encodeLine(.output(json: #"{"segments":[]}"#, language: "en"))), as: UTF8.self).trimmingCharacters(in: .newlines)

        let script = """
        read req
        printf '%s\\n' '\(stageLine)'
        printf '%s\\n' '\(progressLine)'
        printf '%s\\n' '\(lineEvent)'
        printf '%s\\n' '\(outputLine)'
        """

        let result = try await WorkerRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            stdinLine: Data("{\"ok\":true}\n".utf8),
            registry: registry
        ) { event in
            events.append(event)
        }

        #expect(result.json == #"{"segments":[]}"#)
        #expect(result.language == "en")
        #expect(events.items == [.stage("Transcribing"), .progress(0.5), .line("You: Hi")])
        #expect(registry.activeCount == 0)
    }

    @Test func runnerSurfacesFailureEventAndUnregistersProcess() async throws {
        let registry = WorkerProcessRegistry()
        let failureLine = String(decoding: try #require(WorkerEvent.encodeLine(.failure("Model file missing"))), as: UTF8.self).trimmingCharacters(in: .newlines)

        await #expect(throws: WorkerRunner.RunnerError.failed("Model file missing")) {
            _ = try await WorkerRunner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "printf '%s\\n' '\(failureLine)'; exit 1"],
                registry: registry
            ) { _ in }
        }
        #expect(registry.activeCount == 0)
    }

    @Test func cancellingRunnerTerminatesChildProcessAndLeavesNoActiveEntry() async throws {
        let registry = WorkerProcessRegistry()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let stageLine = String(decoding: try #require(WorkerEvent.encodeLine(.stage("Working"))), as: UTF8.self)
            .trimmingCharacters(in: .newlines)

        let task = Task {
            defer { startedContinuation.finish() }
            _ = try await WorkerRunner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "printf '%s\\n' '\(stageLine)'; exec sleep 30"],
                registry: registry
            ) { _ in
                startedContinuation.yield()
            }
        }
        for await _ in started { break }
        #expect(registry.activeCount == 1)

        task.cancel()
        await #expect(throws: WorkerRunner.RunnerError.cancelled) {
            _ = try await task.value
        }
        #expect(registry.activeCount == 0)
    }
}
