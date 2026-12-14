import AVFoundation
import Foundation
import Observation

/// Plays a meeting with AVAudioEngine. A separate-files meeting has one player node per file, started
/// together on the same host time and mixed by the engine's main mixer, so nothing is mixed on disk.
@MainActor @Observable
final class MeetingPlayer {
    private(set) var position: Double = 0 { didSet { onPosition?(position) } }
    /// Called on the main actor whenever the playhead moves, so the transcript can follow it without watching a 30 Hz value.
    @ObservationIgnored var onPosition: ((Double) -> Void)?
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var failure: String?
    /// The picture that plays with the audio, when the meeting has a webcam.mp4.
    @ObservationIgnored var video: MeetingVideo?

    private let engine = AVAudioEngine()
    private var nodes: [AVAudioPlayerNode] = []
    private var files: [AVAudioFile] = []
    /// Bumped on every seek, pause and load: a node's completion handler from before it must not end the new play.
    private var generation = 0
    private var ticker: Timer?
    private var configObserver: (any NSObjectProtocol)?

    init() {
        #if DEMO_MODE
        engine.mainMixerNode.outputVolume = 0
        #endif
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
    }

    isolated deinit {
        ticker?.invalidate()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }

    func load(_ urls: [URL]) {
        stopEngine()
        nodes.forEach { engine.detach($0) }
        nodes = []; files = []; position = 0; duration = 0; failure = nil
        video?.seek(to: 0)
        for url in urls {
            do {
                let file = try AVAudioFile(forReading: url)
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
                nodes.append(node); files.append(file)
                duration = max(duration, Double(file.length) / file.processingFormat.sampleRate)
            } catch {
                failure = String(localized: "This meeting’s audio could not be opened: \(error.localizedDescription)")
            }
        }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard !files.isEmpty else { return }
        if position >= duration - 0.05 { position = 0 }
        start(at: position)
    }

    func pause() {
        guard isPlaying else { return }
        position = currentTime()
        stopEngine()
    }

    /// Moves the playhead; keeps playing when it was playing.
    func seek(to seconds: Double) {
        let target = min(max(seconds, 0), duration)
        position = target
        if isPlaying { start(at: target) } else { video?.seek(to: target) }
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    private func start(at seconds: Double) {
        stopNodes()
        generation += 1
        let mine = generation
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            failure = String(localized: "Playback could not start: \(error.localizedDescription)")
            isPlaying = false
            return
        }
        for (node, file) in zip(nodes, files) {
            let rate = file.processingFormat.sampleRate
            let first = min(AVAudioFramePosition(seconds * rate), file.length)
            let frames = AVAudioFrameCount(max(file.length - first, 0))
            guard frames > 0 else { continue }
            node.scheduleSegment(file, startingFrame: first, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.ended(generation: mine) }
            }
        }
        // One start time for every node keeps the files in step.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        nodes.forEach { $0.play(at: when) }
        // The picture starts on the same host time as the audio nodes, so the two stay in step.
        video?.start(at: seconds, hostTime: when.hostTime)
        base = seconds
        isPlaying = true
        startTicker()
    }

    private var base: Double = 0

    private func ended(generation mine: Int) {
        guard mine == generation, isPlaying else { return }
        stopEngine()
        position = duration
    }

    private func currentTime() -> Double {
        guard let node = nodes.first, let time = node.lastRenderTime, let player = node.playerTime(forNodeTime: time) else { return position }
        return min(max(base + Double(player.sampleTime) / player.sampleRate, 0), duration)
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.position = self.currentTime()
            }
        }
    }

    private func stopNodes() { nodes.forEach { $0.stop() } }

    private func stopEngine() {
        generation += 1
        stopNodes()
        engine.pause()
        ticker?.invalidate(); ticker = nil
        isPlaying = false
        video?.pause(at: position)
    }

    /// The output device changed (headphones plugged in): the engine stopped itself; carry on from where it was.
    private func outputChanged() {
        guard isPlaying else { return }
        let at = currentTime()
        position = at
        start(at: at)
    }
}
