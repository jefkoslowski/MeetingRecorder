import Foundation

/// Keeps one track in step with the clock, as the original's Timeline: a track
/// that falls behind (a device dropped, a Bluetooth headset switched profile)
/// catches up with silence, and time spent paused does not count.
/// Times are seconds on any monotonic clock.
public struct Timeline: Sendable {
    /// Nothing for this long counts as a quiet spell.
    public static let stall = 0.25

    private var origin: Double
    private var pausedAt: Double?
    private var lastArrival: Double
    private var quiet = false
    /// Frames in the file, silence included.
    public private(set) var frames = 0

    public init(at time: Double) { origin = time; lastArrival = time }

    public mutating func setPaused(_ paused: Bool, at time: Double) {
        if paused {
            if pausedAt == nil { pausedAt = time }
        } else if let began = pausedAt {
            origin += max(0, time - began)
            lastArrival = time
            pausedAt = nil
        }
    }

    private func due(at time: Double) -> Int { Int(max(0, time - origin) * Double(PCM.rate)) }

    /// Silence to write before a chunk of `chunkFrames` that arrives at `time`:
    /// what the track is short of, but only after a quiet spell or at a device's
    /// first chunk. A read that returns at once finds audio that was only
    /// waiting for us, and the track catches up by itself.
    public mutating func silenceBefore(chunkFrames: Int, at time: Double, first: Bool = false) -> Int {
        if first || time - lastArrival > Timeline.stall { quiet = true }
        lastArrival = time
        guard quiet else { return 0 }
        return max(0, due(at: time) - frames - chunkFrames)
    }

    /// Silence to write when no chunk has come for a while (a device that is
    /// gone), so the track follows the clock. Zero while paused or flowing.
    public mutating func silenceWhenIdle(at time: Double) -> Int {
        guard pausedAt == nil, time - lastArrival > Timeline.stall else { return 0 }
        quiet = true
        return max(0, due(at: time) - frames)
    }

    public mutating func wrote(_ count: Int) { frames += count; quiet = false }
}
