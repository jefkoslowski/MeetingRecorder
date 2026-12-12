import Foundation

/// A raw track on disk: Int16 little-endian mono at 48 kHz, appended as it arrives
/// so a crash loses at most the last unwritten chunk.
public final class RawTrackWriter {
    private let handle: FileHandle
    public let url: URL

    public init(url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.url = url
    }

    public func append(_ samples: [Int16]) throws {
        guard !samples.isEmpty else { return }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try handle.write(contentsOf: data)
    }

    public func appendSilence(frames: Int) throws {
        var left = frames
        let zeros = [Int16](repeating: 0, count: PCM.chunkFrames)
        while left > 0 { let n = min(left, zeros.count); try append(Array(zeros[..<n])); left -= n }
    }

    public func close() { try? handle.synchronize(); try? handle.close() }
}

/// Reads a raw track in blocks.
public final class RawTrackReader {
    private let handle: FileHandle?
    public init(url: URL) { handle = try? FileHandle(forReadingFrom: url) }
    public static func frameCount(of url: URL) -> Int {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
        return size / PCM.bytesPerFrame
    }
    /// Up to `count` samples; fewer at the end, empty after it.
    public func read(_ count: Int) -> [Int16] {
        guard let data = try? handle?.read(upToCount: count * 2), !data.isEmpty else { return [] }
        return data.withUnsafeBytes { raw in
            (0..<data.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }
    public func close() { try? handle?.close() }
}
