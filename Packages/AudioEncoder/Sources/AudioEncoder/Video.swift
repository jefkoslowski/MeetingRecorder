import AVFoundation
import CoreMedia
import Foundation

/// How `webcam.mp4` is made from the parts of a recording, as planned by the Rust core (core/src/webcam.rs).
public struct VideoPlan: Decodable, Sendable {
    public struct Piece: Decodable, Sendable {
        public var file: String
        /// Where the piece sits in the output, in seconds.
        public var at: Double
        public var length: Double
        public init(file: String, at: Double, length: Double) { self.file = file; self.at = at; self.length = length }
    }
    public var joinedUp: Bool
    public var pieces: [Piece]
    /// The stretches no piece covers, to be filled with black; empty when the pieces join up.
    public var black: [Gap]
    /// As long as the audio.
    public var total: Double
    public var out: String
    enum CodingKeys: String, CodingKey { case joinedUp = "joined_up", pieces, black, total, out }
    public init(joinedUp: Bool, pieces: [Piece], black: [Gap] = [], total: Double, out: String) {
        self.joinedUp = joinedUp; self.pieces = pieces; self.black = black; self.total = total; self.out = out
    }

    /// A stretch of black: the core writes it as `[start, length]`.
    public struct Gap: Decodable, Sendable {
        public var start: Double, length: Double
        public init(start: Double, length: Double) { self.start = start; self.length = length }
        public init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            start = try list.decode(Double.self); length = try list.decode(Double.self)
        }
    }
}

/// Writes camera frames as one picture-only MP4: one part of a recording. Frames come from one capture queue.
public final class PartWriter: @unchecked Sendable {
    public let url: URL
    private let writer: AVAssetWriter
    private var input: AVAssetWriterInput?
    private let lock = NSLock()
    private var first: CMTime?
    private var last: CMTime?

    public init(url: URL) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    }

    /// When the first frame was captured, on the clock the camera stamps its frames with.
    public var firstFrameTime: CMTime? { lock.withLock { first } }

    /// How much picture the file holds so far: from the first frame to the end of the newest one.
    public var length: Double { lock.withLock { first.flatMap { f in last.map { max(0, ($0 - f).seconds) } } ?? 0 } }

    /// Adds a frame; a frame the encoder has no room for is dropped. Returns true when this was the first frame written.
    @discardableResult
    public func append(_ sample: CMSampleBuffer) -> Bool {
        guard CMSampleBufferIsValid(sample), let pixels = CMSampleBufferGetImageBuffer(sample) else { return false }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        lock.lock(); defer { lock.unlock() }
        if input == nil {
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(width * height * 3, 1_000_000), AVVideoExpectedSourceFrameRateKey: 30],
            ]
            let new = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            new.expectsMediaDataInRealTime = true
            guard writer.canAdd(new) else { return false }
            writer.add(new)
            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: time)
            input = new; first = time
        }
        guard let input, let first, time >= (last ?? first), input.isReadyForMoreMediaData, writer.status == .writing else { return false }
        let wasEmpty = last == nil
        guard input.append(sample) else { return false }
        let duration = CMSampleBufferGetDuration(sample)
        last = time + (duration.isValid && duration.seconds > 0 ? duration : CMTime(value: 1, timescale: 30))
        return wasEmpty
    }

    /// Closes the file. False when no frame was written; the file is then removed.
    public func finish() async -> Bool {
        let (input, last, wrote) = lock.withLock { (self.input, self.last, self.last != nil) }
        guard wrote, let input, let last else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return false
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: last)
        await writer.finishWriting()
        return writer.status == .completed
    }

    /// Stops without keeping the file, for a recording thrown away.
    public func cancel() {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: url)
    }
}

public enum VideoTools {
    static let size = CGSize(width: 1_920, height: 1_080)

    /// Makes `plan.out`. Parts that join up are copied as they are. Otherwise black pictures are made for the
    /// stretches no part covers and everything is laid one after the other, scaled to fit 1920 × 1080 and
    /// encoded once more: a composition with empty stretches does not keep them on export.
    public static func join(_ plan: VideoPlan) async throws {
        let out = URL(fileURLWithPath: plan.out)
        try? FileManager.default.removeItem(at: out)
        let ordered = plan.pieces.sorted { $0.at < $1.at }
        if plan.joinedUp, (try? await export(ordered, to: out, encode: false)) != nil { return }
        try? FileManager.default.removeItem(at: out)
        let work = out.deletingLastPathComponent().appendingPathComponent(".black-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var laid = ordered
        for (n, gap) in plan.black.enumerated() {
            let file = work.appendingPathComponent("black-\(n).mp4")
            try await writeBlack(to: file, length: gap.length)
            laid.append(VideoPlan.Piece(file: file.path, at: gap.start, length: gap.length))
        }
        laid.sort { $0.at < $1.at }
        try await export(laid, to: out, encode: true)
    }

    private static func export(_ pieces: [VideoPlan.Piece], to out: URL, encode: Bool) async throws {
        let composition = AVMutableComposition()
        var assets: [AVURLAsset] = []
        defer { withExtendedLifetime(assets) {} }
        var at = CMTime.zero
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
        // One composition track holds every piece, so its one layer instruction changes transform where each piece starts.
        var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        for piece in pieces {
            let loaded = try await load(piece)
            assets.append(loaded.asset)
            try track.insertTimeRange(loaded.range, of: loaded.track, at: at)
            layer.setTransform(fit(try await loaded.track.load(.naturalSize)), at: at)
            at = at + loaded.range.duration
        }
        let preset = encode ? AVAssetExportPreset1920x1080 : AVAssetExportPresetPassthrough
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { throw CocoaError(.fileWriteUnknown) }
        if encode {
            var instruction = AVVideoCompositionInstruction.Configuration()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
            instruction.layerInstructions = [AVVideoCompositionLayerInstruction(configuration: layer)]
            var video = AVVideoComposition.Configuration()
            video.instructions = [AVVideoCompositionInstruction(configuration: instruction)]
            video.renderSize = size
            video.frameDuration = CMTime(value: 1, timescale: 30)
            session.videoComposition = AVVideoComposition(configuration: video)
        }
        try await session.export(to: out, as: .mp4)
    }

    /// A black picture of `length` seconds, a frame every half second, small: the final encode scales it.
    private static func writeBlack(to url: URL, length: Double) async throws {
        let width = 640, height = 360, step = 0.5
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixels)
        guard let black = pixels else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(black, [])
        memset(CVPixelBufferGetBaseAddress(black), 0, CVPixelBufferGetBytesPerRow(black) * height)
        CVPixelBufferUnlockBaseAddress(black, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: black, formatDescriptionOut: &format)
        guard let format else { throw CocoaError(.fileWriteUnknown) }
        var at = 0.0
        while at < length {
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(2))
            }
            var timing = CMSampleTimingInfo(duration: CMTime(seconds: min(step, length - at), preferredTimescale: 600), presentationTimeStamp: CMTime(seconds: at, preferredTimescale: 600), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: black, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
            guard let sample, input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            at += step
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// A track is only valid while its asset is alive, so both are returned and the caller keeps the asset until the export is done.
    private static func load(_ piece: VideoPlan.Piece) async throws -> (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange) {
        let asset = AVURLAsset(url: URL(fileURLWithPath: piece.file))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let have = try await asset.load(.duration).seconds
        return (asset, track, CMTimeRange(start: .zero, duration: CMTime(seconds: min(piece.length, have), preferredTimescale: 600)))
    }

    /// Scales a picture to fit the output, centred, keeping its shape.
    private static func fit(_ natural: CGSize) -> CGAffineTransform {
        guard natural.width > 0, natural.height > 0 else { return .identity }
        let scale = min(size.width / natural.width, size.height / natural.height)
        let x = (size.width - natural.width * scale) / 2, y = (size.height - natural.height * scale) / 2
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: x, y: y))
    }

    /// Copies `from..<from + length` seconds of a video as it was recorded; the MP4's edit list makes it start on the selected frame.
    public static func cut(_ source: URL, to target: URL, from: Double, length: Double) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        session.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48_000), duration: CMTime(seconds: length, preferredTimescale: 48_000))
        try await session.export(to: target, as: .mp4)
    }
}
