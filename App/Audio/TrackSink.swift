import Foundation

/// One input as the capture code sees it: samples go in from the audio thread; the core meters
/// them and, while recording, writes them.
final class TrackSink: @unchecked Sendable {
    let id: String
    let kind: Core.TrackKind
    let name: String
    let track = Core.Track()

    init(id: String, kind: Core.TrackKind, name: String) { self.id = id; self.kind = kind; self.name = name }

    func receive(_ samples: [Int16]) { track.receive(samples) }
    /// Call when the capture behind this sink is rebuilt, before its audio flows again.
    func rearm() { track.rearm() }
}
