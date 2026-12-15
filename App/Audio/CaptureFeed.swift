@preconcurrency import AVFoundation

/// One capture's audio on its way to its track: each buffer converted and delivered in order, and at `finish` the frames
/// the converter still holds back, so the track gets every frame the device delivered before it stopped.
final class CaptureFeed: @unchecked Sendable {
    typealias Deliver = @Sendable (_ samples: [Int16], _ hostTime: UInt64) -> Void

    private let deliver: Deliver
    // Held across converting and delivering, so the held-back frames cannot reach the track ahead of a buffer that
    // the device's thread is still converting.
    private let lock = NSLock()
    private var converter: PCMConverter?
    private var format: AVAudioFormat?
    private var finished = false

    init(deliver: @escaping Deliver) { self.deliver = deliver }

    /// For a device whose format is known up front: nil when that format cannot be converted.
    convenience init?(format: AVAudioFormat, deliver: @escaping Deliver) {
        guard let converter = PCMConverter(from: format) else { return nil }
        self.init(deliver: deliver)
        self.converter = converter
        self.format = format
    }

    /// A buffer in a new format gets a new converter. `hostTime` is when its first sample was captured, 0 when unknown.
    func receive(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if format != buffer.format { converter = PCMConverter(from: buffer.format); format = buffer.format }
        if let converter { deliver(converter.convert(buffer), hostTime) }
    }

    /// Call after the device has stopped and before its track ends. Buffers that still arrive afterwards are dropped.
    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        // The held-back frames carry no capture time of their own.
        if let converter { deliver(converter.flush(), 0) }
    }
}
