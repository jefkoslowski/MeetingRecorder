#if DEMO_MODE
import AppKit
import Foundation

/// The demo build: the real app over a scratch folder, with the bench's synthetic call as the two inputs.
/// Compiled only by the Demo configuration; scripts/test.sh fails when a Release build carries any of it.
enum DemoMode {
    /// The scratch folder, named by `MEETING_DEMO_DIR`. A demo build refuses to run without one, so it can never touch the real folders.
    static let root: URL = {
        guard let path = ProcessInfo.processInfo.environment["MEETING_DEMO_DIR"], path.hasPrefix("/") else {
            fatalError("MEETING_DEMO_DIR must be an absolute path to a scratch folder")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()
    static var supportRoot: URL { root.appendingPathComponent("Support", isDirectory: true) }
    static var meetingsRoot: URL { root.appendingPathComponent("Meetings", isDirectory: true) }
    static var framesRoot: URL { root.appendingPathComponent("frames", isDirectory: true) }

    static let microphones = [Core.Microphone(id: "demo-microphone", name: "Microphone")]
    static let feed: DemoFeed = {
        guard let path = ProcessInfo.processInfo.environment["MEETING_DEMO_FIXTURE"] else { fatalError("MEETING_DEMO_FIXTURE must name a bench fixture folder") }
        do { return try DemoFeed(fixture: URL(fileURLWithPath: path, isDirectory: true)) } catch { fatalError("The demo fixture could not be read: \(error)") }
    }()

    /// Runs before anything reads a setting: a clean preferences domain, onboarding done, the one name the call uses for your side.
    static func prepare() {
        let defaults = UserDefaults.standard
        if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }
        defaults.set(true, forKey: "onboardingDone")
        defaults.set("You", forKey: "yourName")
        defaults.set("en", forKey: "language")
        defaults.set(false, forKey: "inspectorShown")
        try? FileManager.default.createDirectory(at: supportRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: meetingsRoot, withIntermediateDirectories: true)
    }
}

/// Plays the call's two sides into the recorder's tracks at real time, in place of the microphone and the process tap.
final class DemoFeed: @unchecked Sendable {
    let mic = TrackSink(id: "demo-microphone", kind: .mic, name: "Microphone")
    let computer = TrackSink(id: "computer", kind: .computer, name: String(localized: "Computer audio"))
    var sinks: [TrackSink] { [mic, computer] }
    /// How much of the call is played: the full file is almost two minutes.
    static let seconds = 40

    private static let rate = 48_000
    private let sides: [(sink: TrackSink, samples: [Int16])]
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    init(fixture: URL) throws {
        func load(_ name: String, _ sink: TrackSink) throws -> (TrackSink, [Int16]) {
            let floats = try AudioLoader.samples(of: fixture.appendingPathComponent(name), rate: Double(Self.rate))
            return (sink, floats.prefix(Self.seconds * Self.rate).map { Int16(max(-1, min(1, $0)) * 32767) })
        }
        sides = [try load("mic.ogg", mic), try load("computer.ogg", computer)]
    }

    /// Starts the feed where the audio's clock begins: sample 0 of each side lands at this instant.
    func begin() {
        stop()
        let began = Core.now
        nonisolated(unsafe) var sent = 0
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: 0.02)
        timer.setEventHandler { [sides] in
            let upTo = min(Int((Core.now - began) * Double(Self.rate)), sides.map(\.samples.count).max() ?? 0)
            guard upTo > sent else { return }
            for side in sides {
                let end = min(upTo, side.samples.count)
                if end > sent { side.sink.track.receive(Array(side.samples[sent..<end]), capturedAt: began + Double(end) / Double(Self.rate)) }
            }
            sent = upTo
        }
        lock.lock(); self.timer = timer; lock.unlock()
        timer.resume()
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        timer?.cancel(); timer = nil
    }
}
#endif
