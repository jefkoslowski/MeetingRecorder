import AVFoundation
import AudioEncoder
import Foundation

/// The camera: one AVCaptureSession that feeds the live preview and, while a part runs, a `PartWriter`.
/// Frames are stamped with the host clock, the same one as `Core.now`, so a frame's place on the
/// audio's clock is its stamp minus when the audio began.
final class WebcamCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "meeting-recorder.webcam")
    private let lock = NSLock()
    private var part: PartWriter?
    private var input: AVCaptureDeviceInput?
    private var newest = 0.0

    /// The `transportType` macOS gives cameras made by software ('virt').
    private static let virtualTransport: Int32 = 0x7669_7274

    /// Every camera now plugged in, built-in, external, Continuity and virtual ones.
    static func cameras() -> [Core.Camera] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
            .map { Core.Camera(id: $0.uniqueID, name: $0.localizedName, virtualCamera: $0.transportType == virtualTransport) }
    }

    override init() {
        super.init()
        session.beginConfiguration()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
    }

    /// Points the session at camera `id`. Returns false when it cannot be opened.
    @discardableResult
    func use(cameraID id: String) -> Bool {
        guard let device = AVCaptureDevice(uniqueID: id), let new = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let input { session.removeInput(input) }
        input = nil
        guard session.canAddInput(new) else { return false }
        session.addInput(new)
        input = new
        return true
    }

    var isRunning: Bool { session.isRunning }

    func start() {
        guard input != nil, !session.isRunning else { return }
        // startRunning blocks until the camera is open.
        queue.async { self.session.startRunning() }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    /// When the newest frame was captured on the `Core.now` clock; 0 before any.
    var newestFrame: Double { lock.withLock { newest } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        newest = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let part = part
        lock.unlock()
        part?.append(sampleBuffer)
    }

    // MARK: Parts

    /// Starts writing picture into `file`. Its first frame is the next one the camera delivers.
    func beginPart(file: URL) throws {
        let writer = try PartWriter(url: file)
        lock.withLock { part = writer }
    }

    /// Waits for the running part's first frame, at most `limit` seconds; its stamp on the `Core.now` clock,
    /// or nil on a timeout, when the part was dropped, or when the waiting task was cancelled.
    func firstFrame(limit: Double) async -> Double? {
        let deadline = Core.now + limit
        while Core.now < deadline && !Task.isCancelled {
            let (running, first) = lock.withLock { (part != nil, part?.firstFrameTime) }
            if let first { return first.seconds }
            if !running { return nil }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// Closes the running part: where its first frame sat on the `Core.now` clock and how long its picture is; nil when it got no frame.
    func endPart() async -> (first: Double, length: Double)? {
        guard let writer = lock.withLock({ let w = part; part = nil; return w }) else { return nil }
        guard let first = writer.firstFrameTime?.seconds else {
            writer.cancel()
            return nil
        }
        let length = writer.length
        return await writer.finish() ? (first, length) : nil
    }

    /// Drops the running part and its file, for a recording thrown away.
    func cancelPart() {
        lock.withLock { let w = part; part = nil; return w }?.cancel()
    }
}
