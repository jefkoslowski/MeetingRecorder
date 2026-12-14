// Encodes numbered PNG frames as a silent H.264 MP4 with the index first (faststart), and prints what it wrote.
//   swift scripts/demo/encode-mp4.swift <frames-dir> <fps> <bits-per-second> <out.mp4>
import AVFoundation
import AppKit

let args = CommandLine.arguments
guard args.count == 5, let fps = Int32(args[2]), let bitrate = Int(args[3]) else { print("usage: encode-mp4 <frames-dir> <fps> <bitrate> <out.mp4>"); exit(2) }
let dir = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[4])
let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
guard let first = files.first, let probe = NSImage(contentsOf: first), let rep = probe.representations.first else { print("no frames"); exit(2) }
let width = rep.pixelsWide, height = rep.pixelsHigh
try? FileManager.default.removeItem(at: out)
let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
writer.shouldOptimizeForNetworkUse = true
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                     AVVideoMaxKeyFrameIntervalKey: Int(fps) * 4, AVVideoExpectedSourceFrameRateKey: Int(fps)],
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
writer.add(input)
guard writer.startWriting() else { print("failed to start: \(String(describing: writer.error))"); exit(1) }
writer.startSession(atSourceTime: .zero)
for (i, file) in files.enumerated() {
    while !input.isReadyForMoreMediaData {
        guard writer.status == .writing else { print("failed: \(String(describing: writer.error))"); exit(1) }
        usleep(5_000)
    }
    guard let image = NSImage(contentsOf: file), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("unreadable \(file.lastPathComponent)"); exit(1) }
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard let buffer else { exit(1) }
    CVPixelBufferLockBaseAddress(buffer, [])
    let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    CVPixelBufferUnlockBaseAddress(buffer, [])
    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps)) else { print("failed: \(String(describing: writer.error))"); exit(1) }
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { print("failed: \(String(describing: writer.error))"); exit(1) }

let asset = AVURLAsset(url: out)
let video = try await asset.loadTracks(withMediaType: .video), audio = try await asset.loadTracks(withMediaType: .audio)
let codec = try await video.first?.load(.formatDescriptions).first.map { CMFormatDescriptionGetMediaSubType($0).description } ?? "none"
let seconds = try await asset.load(.duration).seconds
print("mp4 video tracks \(video.count) audio tracks \(audio.count) codec \(codec) \(width)x\(height) \(String(format: "%.2f", seconds)) s")
