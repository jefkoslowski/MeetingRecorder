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

    // Intent: a trimmed copy of a meeting (the original's trim.rs) cuts each audio file on the selected range without changing the original.
    @Test func cuttingFlacKeepsTheSelectedSamplesExactly() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 4, channels: 1)
        let source = dir.appendingPathComponent("a.flac")
        try AudioEncoder.encode(EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: source.path, channels: 1, codec: .flac, bitrate: 0))
        let copy = dir.appendingPathComponent("cut.flac")
        #expect(try AudioEncoder.cut(input: source, output: copy, start: 1.35, duration: 1.0) == 48_000)
        let f = try AVAudioFile(forReading: copy)
        #expect(f.length == 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 48_000)!
        try f.read(into: buffer)
        let first = 1.35 * 48_000
        for offset in [0, 777, 47_999] {
            let expected = Float(Int16(8000 * sin((first + Double(offset)) * 0.057))) / 32768
            #expect(abs(buffer.floatChannelData![0][offset] - expected) < 1e-4)
        }
        #expect(try AVAudioFile(forReading: source).length == 4 * 48_000)
    }

    @Test func cuttingAacGivesAacOfTheRangeLength() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 4, channels: 2)
        let source = dir.appendingPathComponent("a.m4a")
        try AudioEncoder.encode(EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: source.path, channels: 2, codec: .aac, bitrate: 96_000))
        let copy = dir.appendingPathComponent("cut.m4a")
        try AudioEncoder.cut(input: source, output: copy, start: 1.0, duration: 2.0)
        let s = try shape(copy)
        #expect(abs(s.seconds - 2) < 0.05 && s.channels == 2)
    }

    @Test func cuttingPastTheEndThrows() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try writeStem(dir.appendingPathComponent("in.stem"), seconds: 1, channels: 1)
        let source = dir.appendingPathComponent("a.flac")
        try AudioEncoder.encode(EncodeJob(input: dir.appendingPathComponent("in.stem").path, output: source.path, channels: 1, codec: .flac, bitrate: 0))
        #expect(throws: (any Error).self) { try AudioEncoder.cut(input: source, output: dir.appendingPathComponent("x.flac"), start: 5, duration: 1) }
    }

    // Intent: "Transcribe file" imports any audio file as the meeting's mono 48 kHz audio.m4a.
    @Test func importingStereo44kHzAudioGivesMono48kHzOfTheSameLength() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("call.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
        // The writer finishes the WAV header when it is released, so it lives in its own scope.
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 3)!
            buffer.frameLength = 44_100 * 3
            for i in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][i] = Float(0.4 * sin(Double(i) * 0.05))
                buffer.floatChannelData![1][i] = Float(0.4 * sin(Double(i) * 0.05))
            }
            try file.write(from: buffer)
        }
        let output = dir.appendingPathComponent("audio.m4a")
        let seconds = try AudioEncoder.convertToMono(input: source, output: output)
        #expect(abs(seconds - 3) < 0.1)
        let s = try shape(output)
        #expect(abs(s.seconds - 3) < 0.1 && s.channels == 1)
        let out = try AVAudioFile(forReading: output)
        #expect(out.processingFormat.sampleRate == 48_000)
        let decoded = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: 48_000)!
        out.framePosition = 48_000
        try out.read(into: decoded)
        let peak = (0..<Int(decoded.frameLength)).map { abs(decoded.floatChannelData![0][$0]) }.max() ?? 0
        #expect(peak > 0.3 && peak < 0.6, "the tone survives the conversion at about its own level")
    }

    @Test func importingSomethingThatIsNotAudioThrows() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let bogus = dir.appendingPathComponent("notes.mp3")
        try Data("not audio".utf8).write(to: bogus)
        #expect(throws: (any Error).self) { try AudioEncoder.convertToMono(input: bogus, output: dir.appendingPathComponent("a.m4a")) }
    }
}
