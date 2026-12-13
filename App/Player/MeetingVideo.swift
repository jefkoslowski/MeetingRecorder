import AVFoundation
import AVKit
import Foundation
import SwiftUI

/// A meeting's webcam.mp4, played without sound in step with `MeetingPlayer`, which tells it when to start, stop and move.
@MainActor
final class MeetingVideo {
    let player = AVPlayer()
    private var loadedURL: URL?

    init() {
        player.isMuted = true
        // Starting at a given host time is only exact when the player does not hold back to buffer.
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// Opens the video, or none with nil.
    func load(_ url: URL?) {
        guard url != loadedURL else { return }
        loadedURL = url
        player.replaceCurrentItem(with: url.map { AVPlayerItem(url: $0) })
    }

    func start(at seconds: Double, hostTime: UInt64) {
        guard loadedURL != nil else { return }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        player.setRate(1, time: time, atHostTime: CMClockMakeHostTimeFromSystemUnits(hostTime))
    }

    func pause(at seconds: Double) {
        guard loadedURL != nil else { return }
        player.pause()
        seek(to: seconds)
    }

    func seek(to seconds: Double) {
        guard loadedURL != nil else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

/// The picture of an `AVPlayer` with no controls: the player belongs to the meeting's transport.
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}
