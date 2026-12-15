@preconcurrency import AVFoundation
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

extension AudioEncoder {
    /// Turns any audio file AVFoundation reads (WAV, MP3, M4A, AIFF, FLAC, CAF) into the mono 48 kHz AAC
    /// `.m4a` a meeting keeps as `audio.m4a`. Returns the length in seconds.
    @discardableResult
    public static func convertToMono(input: URL, output: URL, bitrate: Int = 64_000) throws -> Double {
        let source = try AVAudioFile(forReading: input)
        guard source.length > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source.processingFormat, to: target)
        else { throw CocoaError(.fileReadCorruptFile) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitrate,
        ]
        let file = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 16_384
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: chunk),
              let writeBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(chunk) * sampleRate / source.processingFormat.sampleRate) + 4_096)
        else { throw CocoaError(.fileWriteUnknown) }
        let readError = InputState<Error?>(nil)
        var written: AVAudioFramePosition = 0
        while true {
            writeBuffer.frameLength = 0
            var failure: NSError?
            let status = converter.convert(to: writeBuffer, error: &failure) { _, inputStatus in
                readBuffer.frameLength = 0
                // Reading at the end throws end-of-file instead of returning no frames.
                if source.framePosition < source.length {
                    do { try source.read(into: readBuffer, frameCount: chunk) } catch { readError.value = error }
                }
                if readBuffer.frameLength == 0 {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return readBuffer
            }
            if let error = readError.value { throw error }
            if status == .error { throw failure ?? CocoaError(.fileWriteUnknown) }
            if writeBuffer.frameLength > 0 {
                try file.write(from: writeBuffer)
                written += AVAudioFramePosition(writeBuffer.frameLength)
            }
            if status == .endOfStream { break }
        }
        guard written > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Double(written) / sampleRate
    }
}

/// State an `AVAudioConverter` input block touches. The block is `@Sendable` but runs synchronously inside
/// `convert`, on the calling thread, so the state is never shared.
private final class InputState<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
