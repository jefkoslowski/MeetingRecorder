import Foundation
import MeetingKit

/// Receives the samples of one input from its audio thread. It always meters;
/// it writes only between `beginRecording` and `endRecording`, and not while
/// paused, so pausing leaves nothing in the file.
final class TrackSink: @unchecked Sendable {
    let id: String
    let kind: TrackKind
    let name: String

    private let lock = NSLock()
    private var writer: RawTrackWriter?
    private var timeline: Timeline?
    private var paused = false
    private var firstChunk = true
    private var peak: Float = 0
    private var heardSound = false
    private let startedMonitoring = ProcessInfo.processInfo.systemUptime

    init(id: String, kind: TrackKind, name: String) { self.id = id; self.kind = kind; self.name = name }

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Called from the capture thread with mono 48 kHz samples.
    func receive(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let top = samples.withUnsafeBufferPointer { Meter.peak(of: $0) }
        let t = Self.now
        lock.lock(); defer { lock.unlock() }
        peak = max(peak, top)
        if top > 0 { heardSound = true }
        guard let writer, var line = timeline, !paused else { return }
        let silence = line.silenceBefore(chunkFrames: samples.count, at: t, first: firstChunk)
        firstChunk = false
        // A failed write loses audio, not the recording; the track catches up with silence.
        try? writer.appendSilence(frames: silence)
        try? writer.append(samples)
        line.wrote(silence + samples.count)
        timeline = line
    }

    /// Called about ten times a second: a device that is gone writes silence to
    /// keep this track in step with the others.
    func tick() {
        let t = Self.now
        lock.lock(); defer { lock.unlock() }
        guard let writer, var line = timeline, !paused else { return }
        let silence = line.silenceWhenIdle(at: t)
        guard silence > 0 else { return }
        try? writer.appendSilence(frames: silence)
        line.wrote(silence)
        timeline = line
    }

    func beginRecording(writer: RawTrackWriter) {
        lock.lock(); defer { lock.unlock() }
        self.writer = writer
        timeline = Timeline(at: Self.now)
        firstChunk = true
        paused = false
    }

    func setPaused(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        paused = value
        timeline?.setPaused(value, at: Self.now)
        if !value { peak = 0 }
    }

    func endRecording() {
        lock.lock(); defer { lock.unlock() }
        writer?.close(); writer = nil; timeline = nil
    }

    /// The loudest peak since the last read.
    func takePeak() -> Float {
        lock.lock(); defer { lock.unlock() }
        let p = peak; peak = 0; return p
    }

    /// True when this input has produced only digital silence for `seconds`
    /// since monitoring began, which is what a denied system-audio permission
    /// looks like (macOS has no API to ask).
    func silentFor(atLeast seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !heardSound && Self.now - startedMonitoring >= seconds
    }
}
