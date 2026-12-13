import AVFoundation

/// One input as the capture code sees it: samples go in from the audio thread; the core meters
/// them and, while recording, writes them.
final class TrackSink: @unchecked Sendable {
    let id: String
    let kind: Core.TrackKind
    let name: String
    let track = Core.Track()
    /// The core's track rate (`RATE` in core/src/format.rs), which converted samples already have.
    private static let rate = 48_000.0

    init(id: String, kind: Core.TrackKind, name: String) { self.id = id; self.kind = kind; self.name = name }

    /// `hostTime` is when the first sample was captured (0 when the system gave none): the core places the chunk by it,
    /// not by when this call happens, which a Bluetooth input delays by a few tenths of a second.
    func receive(_ samples: [Int16], hostTime: UInt64) {
        let captured = hostTime == 0 ? Core.now : AVAudioTime.seconds(forHostTime: hostTime)
        track.receive(samples, capturedAt: captured + Double(samples.count) / Self.rate)
    }
    /// Call when the capture behind this sink is rebuilt, before its audio flows again.
    func rearm() { track.rearm() }
}
