import AVFoundation
import Foundation

/// One file to encode, as planned by the Rust core: Int16 little-endian interleaved 48 kHz samples to AAC or FLAC.
public struct EncodeJob: Codable, Equatable, Sendable {
    public enum Codec: String, Codable, Sendable { case aac, flac }
    public var input: String
    public var output: String
    public var channels: Int
    public var codec: Codec
    public var bitrate: Int

    public init(input: String, output: String, channels: Int, codec: Codec, bitrate: Int) {
        self.input = input; self.output = output; self.channels = channels; self.codec = codec; self.bitrate = bitrate
    }
}

public enum AudioEncoder {
    public static let sampleRate = 48_000.0

    /// Encodes `job` and returns the number of frames written.
    @discardableResult
    public static func encode(_ job: EncodeJob) throws -> Int {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: job.channels]
        switch job.codec {
        case .aac:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = job.bitrate
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
        }
        let output = URL(fileURLWithPath: job.output)
        let file = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: job.input))
        defer { try? handle.close() }
        let channels = job.channels
        let chunkFrames = Int(sampleRate)
        var written = 0
        while let data = try handle.read(upToCount: chunkFrames * channels * 2), data.count >= channels * 2 {
            let frames = data.count / (channels * 2)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            data.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for c in 0..<channels {
                    let dest = buffer.floatChannelData![c]
                    for i in 0..<frames { dest[i] = Float(Int16(littleEndian: samples[i * channels + c])) / 32768 }
                }
            }
            try file.write(from: buffer)
            written += frames
        }
        return written
    }
}

extension AudioEncoder {
    /// Copies `duration` seconds of `input` starting at `start` into `output`: FLAC stays FLAC and cuts on the sample;
    /// anything else becomes AAC with the source's channels and sample rate. Returns the frames written.
    @discardableResult
    public static func cut(input: URL, output: URL, start: Double, duration: Double) throws -> Int {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let channels = Int(format.channelCount)
        var settings: [String: Any] = [AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: channels]
        if output.pathExtension.lowercased() == "flac" {
            settings[AVFormatIDKey] = kAudioFormatFLAC
        } else {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = channels == 1 ? 64_000 : 96_000
        }
        let first = min(max(AVAudioFramePosition(start * format.sampleRate), 0), source.length)
        let wanted = min(AVAudioFramePosition(duration * format.sampleRate), source.length - first)
        guard wanted > 0 else { throw CocoaError(.fileReadCorruptFile) }
        source.framePosition = first
        let file = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = AVAudioFrameCount(format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw CocoaError(.fileWriteUnknown) }
        var written: AVAudioFramePosition = 0
        while written < wanted {
            let frames = AVAudioFrameCount(min(AVAudioFramePosition(chunk), wanted - written))
            try source.read(into: buffer, frameCount: frames)
            if buffer.frameLength == 0 { break }
            try file.write(from: buffer)
            written += AVAudioFramePosition(buffer.frameLength)
        }
        return Int(written)
    }
}
