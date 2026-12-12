import AVFoundation
import Foundation
import Testing
@testable import AudioEncoder

// Intent: audio is saved as .m4a (AAC) and per-microphone files as FLAC; the Rust core plans the jobs, this encodes them.

@Suite("AudioEncoder")
struct AudioEncoderTests {
    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `seconds` of interleaved Int16 samples: channel 0 a tone, channel 1 (if any) silence.
    func writeStem(_ url: URL, seconds: Int, channels: Int) throws {
        var samples = [Int16]()
        samples.reserveCapacity(seconds * 48_000 * channels)
        for i in 0..<seconds * 48_000 {
            samples.append(Int16(8000 * sin(Double(i) * 0.057)))
            if channels == 2 { samples.append(0) }
        }
        try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: url)
    }

    func shape(_ url: URL) throws -> (seconds: Double, channels: Int) {
        let f = try AVAudioFile(forReading: url)
        return (Double(f.length) / f.processingFormat.sampleRate, Int(f.processingFormat.channelCount))
    }

    @Test func monoAacKeepsItsLength() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 3, channels: 1)
        let job = EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: dir.appendingPathComponent("a.m4a").path, channels: 1, codec: .aac, bitrate: 64_000)
        #expect(try AudioEncoder.encode(job) == 3 * 48_000)
        let s = try shape(URL(fileURLWithPath: job.output))
        #expect(abs(s.seconds - 3) < 0.1 && s.channels == 1)
    }

    @Test func stereoAacHasTwoChannels() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 2, channels: 2)
        let job = EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: dir.appendingPathComponent("a.m4a").path, channels: 2, codec: .aac, bitrate: 96_000)
        try AudioEncoder.encode(job)
        #expect(try shape(URL(fileURLWithPath: job.output)).channels == 2)
    }

    @Test func flacIsLossless() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 1, channels: 1)
        let job = EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: dir.appendingPathComponent("a.flac").path, channels: 1, codec: .flac, bitrate: 0)
        try AudioEncoder.encode(job)
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: job.output))
        let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 48_000)!
        try f.read(into: buffer)
        // Sample 100 of the tone: 8000 * sin(100 * 0.057), as Int16, then scaled to float.
        let expected = Float(Int16(8000 * sin(100 * 0.057))) / 32768
        #expect(abs(buffer.floatChannelData![0][100] - expected) < 1e-4)
    }
}
