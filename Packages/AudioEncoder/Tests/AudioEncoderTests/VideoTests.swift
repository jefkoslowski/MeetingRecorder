import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import AudioEncoder

// Intent: webcam.mp4 keeps time with the audio: parts join up, a camera turned off or on mid-recording
// leaves black, and a trimmed copy cuts the video too (the original's webcam.rs and trim.rs).

@Suite("Video")
struct VideoTests {
    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A camera part of `seconds` at 10 frames a second, every frame `gray`, stamped from `base` as a capture clock would be.
    func makePart(_ url: URL, seconds: Double, gray: UInt8, base: Double = 123_456, width: Int = 320, height: Int = 180) async throws -> PartWriter {
        let part = try PartWriter(url: url)
        var format: CMVideoFormatDescription?
        for n in 0..<Int(seconds * 10) {
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixels)
            let buffer = try #require(pixels)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(gray), CVPixelBufferGetBytesPerRow(buffer) * height)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if format == nil { CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 10), presentationTimeStamp: CMTime(seconds: base + Double(n) / 10, preferredTimescale: 600), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &sample)
            part.append(try #require(sample))
            // The writer takes frames as a real-time input: give it a moment to drain.
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await part.finish())
        return part
    }

    /// The average brightness, 0 to 1, of the frame at `seconds`.
    func brightness(_ url: URL, at seconds: Double) async throws -> Double {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel[0]) / 255
    }

    func duration(_ url: URL) async throws -> Double { try await AVURLAsset(url: url).load(.duration).seconds }

    @Test func aPartStartsAtZeroWhateverTheCaptureClockSaid() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let part = try await makePart(dir.appendingPathComponent("p.mp4"), seconds: 1, gray: 200)
        #expect(abs(part.length - 1) < 0.01)
        #expect(abs(try await duration(part.url) - 1) < 0.15)
    }

    @Test func aCameraTurnedOnLaterAndOffEarlyIsPaddedWithBlack() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let part = try await makePart(dir.appendingPathComponent("p.mp4"), seconds: 1.5, gray: 220)
        // On after 2 s, off at 3.5 s, of 6 s of audio.
        let out = dir.appendingPathComponent("webcam.mp4")
        try await VideoTools.join(VideoPlan(joinedUp: false, pieces: [.init(file: part.url.path, at: 2, length: 1.5)], black: [.init(start: 0, length: 2), .init(start: 3.5, length: 2.5)], total: 6, out: out.path))
        #expect(abs(try await duration(out) - 6) < 0.2)
        #expect(try await brightness(out, at: 1) < 0.05)
        #expect(try await brightness(out, at: 2.75) > 0.7)
        #expect(try await brightness(out, at: 5) < 0.05)
    }

    @Test func partsThatJoinUpAreCopiedWithoutBlackBetweenThem() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = try await makePart(dir.appendingPathComponent("a.mp4"), seconds: 1, gray: 220)
        let b = try await makePart(dir.appendingPathComponent("b.mp4"), seconds: 1, gray: 140, base: 999)
        let out = dir.appendingPathComponent("webcam.mp4")
        try await VideoTools.join(VideoPlan(joinedUp: true, pieces: [.init(file: a.url.path, at: 0, length: 1), .init(file: b.url.path, at: 1, length: 1)], total: 2, out: out.path))
        #expect(abs(try await duration(out) - 2) < 0.2)
        #expect(try await brightness(out, at: 0.5) > 0.7)
        let second = try await brightness(out, at: 1.5)
        #expect(second > 0.4 && second < 0.7)
    }

    @Test func aTrimmedCopyHoldsOnlyTheSelectedPartOfThePicture() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = try await makePart(dir.appendingPathComponent("a.mp4"), seconds: 1.5, gray: 230)
        let b = try await makePart(dir.appendingPathComponent("b.mp4"), seconds: 1.5, gray: 30, base: 5_000)
        let whole = dir.appendingPathComponent("whole.mp4")
        try await VideoTools.join(VideoPlan(joinedUp: false, pieces: [.init(file: a.url.path, at: 0, length: 1.5), .init(file: b.url.path, at: 1.5, length: 1.5)], total: 3, out: whole.path))
        let cut = dir.appendingPathComponent("cut.mp4")
        try await VideoTools.cut(whole, to: cut, from: 1.5, length: 1.5)
        #expect(abs(try await duration(cut) - 1.5) < 0.2)
        #expect(try await brightness(cut, at: 0.5) < 0.3)
    }
}
