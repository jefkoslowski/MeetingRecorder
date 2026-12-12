import AVFoundation
import CoreAudio
import MeetingKit

/// One microphone through its own AVAudioEngine, bound to a specific device.
final class MicCapture: @unchecked Sendable {
    let sink: TrackSink
    private let uid: String
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var running = false

    init(microphone: Microphone) {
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
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let converter = PCMConverter(from: format) else { return false }
        let sink = sink
        engine.inputNode.removeTap(onBus: 0)
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.receive(converter.convert(buffer))
        }
        engine.prepare()
        do { try engine.start() } catch { engine.inputNode.removeTap(onBus: 0); return false }
        running = true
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
        running = false
    }
}
