import AVFoundation
import CoreAudio

/// One microphone through its own AVAudioEngine, bound to a specific device.
final class MicCapture: @unchecked Sendable {
    let sink: TrackSink
    private let uid: String
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var running = false
    private var feed: CaptureFeed?

    init(microphone: Core.Microphone) {
        uid = microphone.id
        sink = TrackSink(id: "mic-\(microphone.id)", kind: .mic, name: microphone.name)
    }

    /// True once the engine runs; false after a failure, to be retried by `restartIfNeeded`.
    @discardableResult
    func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return true }
        guard let device = AudioDevices.deviceID(forUID: uid), let unit = engine.inputNode.audioUnit else { return false }
        var id = device
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioObjectID>.size)) == noErr
        else { return false }
        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { return false }
        let sink = sink
        engine.inputNode.removeTap(onBus: 0)
        // A Bluetooth headset changes its format when its microphone opens (about 16 kHz instead of 48 kHz). A tap
        // installed with a format read just before can then mismatch the hardware, which raises an Objective-C
        // exception that Swift cannot catch and aborts the app. Passing no format takes whatever the node has,
        // and the feed converts each format the buffers come in.
        let feed = CaptureFeed { samples, hostTime in sink.receive(samples, hostTime: hostTime) }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, when in
            feed.receive(buffer, hostTime: when.isHostTimeValid ? when.hostTime : 0)
        }
        sink.rearm()
        engine.prepare()
        do { try engine.start() } catch { engine.inputNode.removeTap(onBus: 0); return false }
        running = true
        self.feed = feed
        // A route change stops the engine; the next retry rebuilds it.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.markStopped()
        }
        return true
    }

    private func markStopped() { lock.lock(); running = false; lock.unlock() }

    func restartIfNeeded() {
        lock.lock(); let isRunning = running && engine.isRunning; lock.unlock()
        if !isRunning {
            lock.lock(); running = false; lock.unlock()
            engine.stop()
            start()
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // An engine that stopped on its own (a route change) held frames from before then, which do not belong at the end.
        if running { feed?.finish() }
        feed = nil
        running = false
    }
}
