import AVFoundation
import Foundation
import Testing

// Intent: keep app memory under 300 MB by unloading heavy diarization and speech models
// after each phase and never retaining them at idle or while recording.

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [String] = []
    private var live = 0
    private(set) var peakLive = 0

    func record(_ event: String) {
        lock.withLock { events.append(event) }
    }

    func markLoaded(_ name: String) {
        lock.withLock {
            live += 1
            peakLive = max(peakLive, live)
            events.append("load:\(name)")
        }
    }

    func markReleased(_ name: String) {
        lock.withLock {
            live -= 1
            events.append("release:\(name)")
        }
    }

    var currentLive: Int { lock.withLock { live } }
}

private final class StubModel: ReleasableModel, @unchecked Sendable {
    let name: String
    let log: EventLog

    init(name: String, log: EventLog) {
        self.name = name
        self.log = log
        log.markLoaded(name)
    }

    func release() async {
        log.markReleased(name)
    }
}

private enum TestFailure: Error, Equatable {
    case boom
}

@Suite("ModelGate and capture buffer lifecycle")
struct ModelGateTests {
    @Test func diarizerReleasesBeforeSpeechEngineLoadsAndBothReleaseWhenDone() async throws {
        let log = EventLog()
        let gate = ModelGate(reclaim: { log.record("reclaim") })

        let value: String = try await gate.runPhased(
            runFirst: true,
            makeFirst: { StubModel(name: "diarizer", log: log) },
            first: { model in
                log.record("use:\(model.name)")
            },
            makeSecond: { StubModel(name: "whisper", log: log) },
            second: { model in
                log.record("use:\(model.name)")
                return "done"
            }
        )

        #expect(value == "done")
        #expect(log.peakLive == 1)
        #expect(log.currentLive == 0)
        #expect(await gate.activeCount == 0)
        #expect(log.events == [
            "load:diarizer",
            "use:diarizer",
            "release:diarizer",
            "reclaim",
            "load:whisper",
            "use:whisper",
            "release:whisper",
            "reclaim",
        ])
    }

    @Test func skippedDiarizationNeverCreatesDiarizerAndStillReleasesSpeechEngine() async throws {
        let log = EventLog()
        let gate = ModelGate(reclaim: { log.record("reclaim") })

        let result: Int = try await gate.runPhased(
            runFirst: false,
            makeFirst: { StubModel(name: "diarizer", log: log) },
            first: { _ in log.record("use:diarizer") },
            makeSecond: { StubModel(name: "parakeet", log: log) },
            second: { model in
                log.record("use:\(model.name)")
                return 42
            }
        )

        #expect(result == 42)
        #expect(log.peakLive == 1)
        #expect(log.currentLive == 0)
        #expect(log.events == [
            "load:parakeet",
            "use:parakeet",
            "release:parakeet",
            "reclaim",
        ])
    }

    @Test func throwingDuringEitherPhaseReleasesLoadedModelAndUnblocksNextRun() async throws {
        let log = EventLog()
        let gate = ModelGate(reclaim: { log.record("reclaim") })

        await #expect(throws: TestFailure.boom) {
            let _: Int = try await gate.runPhased(
                runFirst: true,
                makeFirst: { StubModel(name: "diarizer", log: log) },
                first: { _ in throw TestFailure.boom },
                makeSecond: { StubModel(name: "whisper", log: log) },
                second: { _ in 1 }
            )
        }
        #expect(log.currentLive == 0)
        #expect(!log.events.contains("load:whisper"))

        await #expect(throws: TestFailure.boom) {
            let _: Int = try await gate.runPhased(
                runFirst: false,
                makeFirst: { StubModel(name: "diarizer", log: log) },
                first: { _ in },
                makeSecond: { StubModel(name: "whisper", log: log) },
                second: { _ in throw TestFailure.boom }
            )
        }
        #expect(log.currentLive == 0)
        #expect(await gate.activeCount == 0)

        let next = try await gate.withModel(make: { StubModel(name: "recovery", log: log) }) { _ in "ok" }
        #expect(next == "ok")
        #expect(log.currentLive == 0)
    }

    @Test func cancellationReleasesActiveModelAndCancelledWaiterDoesNotLeakGate() async throws {
        let log = EventLog()
        let gate = ModelGate(reclaim: { log.record("reclaim") })
        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()

        let active = Task {
            defer { enteredContinuation.finish() }
            try await gate.withModel(make: { StubModel(name: "active", log: log) }) { _ in
                enteredContinuation.yield()
                try await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in enteredStream { break }

        let queued = Task {
            try await gate.withModel(make: { StubModel(name: "queued", log: log) }) { _ in }
        }
        while await gate.waiterCount == 0 {
            await Task.yield()
        }
        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }

        active.cancel()
        await #expect(throws: CancellationError.self) { try await active.value }

        #expect(log.currentLive == 0)
        #expect(await gate.activeCount == 0)
        #expect(log.events.contains("release:active"))
        #expect(!log.events.contains("load:queued"))

        let after = try await gate.withModel(make: { StubModel(name: "after", log: log) }) { _ in true }
        #expect(after)
        #expect(log.currentLive == 0)
    }

    @Test func concurrentPhasedRunsNeverHoldTwoModelsAtOnce() async throws {
        let log = EventLog()
        let gate = ModelGate(reclaim: { log.record("reclaim") })
        let (firstEntered, firstEnteredContinuation) = AsyncStream<Void>.makeStream()
        let (releaseFirst, releaseFirstContinuation) = AsyncStream<Void>.makeStream()

        let first = Task {
            defer { firstEnteredContinuation.finish() }
            try await gate.runPhased(
                runFirst: true,
                makeFirst: { StubModel(name: "d1", log: log) },
                first: { _ in
                    firstEnteredContinuation.yield()
                    for await _ in releaseFirst { break }
                },
                makeSecond: { StubModel(name: "e1", log: log) },
                second: { _ in }
            )
        }
        for await _ in firstEntered { break }

        let second = Task {
            try await gate.runPhased(
                runFirst: true,
                makeFirst: { StubModel(name: "d2", log: log) },
                first: { _ in },
                makeSecond: { StubModel(name: "e2", log: log) },
                second: { _ in }
            )
        }
        while await gate.waiterCount == 0 {
            await Task.yield()
        }
        releaseFirstContinuation.yield()
        releaseFirstContinuation.finish()

        try await first.value
        try await second.value
        #expect(log.peakLive == 1)
        #expect(log.currentLive == 0)
        #expect(await gate.activeCount == 0)
    }

    // Intent: keep recording audio conversion low-memory by reusing the conversion buffer
    // across callbacks without corrupting samples when input sizes change.
    @Test func pcmConverterReusesOutputBufferAcrossVaryingFrameSizes() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
        let converter = try #require(PCMConverter(from: format))

        for frames in [512, 2048, 512, 1024] {
            let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            input.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames {
                let sample = Float(0.5 * sin(Double(i) * 0.08))
                input.floatChannelData![0][i] = sample
                input.floatChannelData![1][i] = sample
            }
            let pcm = converter.convert(input)
            let expectedApprox = Int(Double(frames) * 48_000 / 44_100)
            #expect(abs(pcm.count - expectedApprox) < 64)
            let peak = pcm.map { Int(abs(Int32($0))) }.max() ?? 0
            #expect(peak > 10_000 && peak < 24_000)
        }
    }
}
