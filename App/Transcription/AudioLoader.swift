import AVFoundation
import COpus
import Foundation

/// Decodes audio files for transcription and import: anything AVFoundation reads, and Ogg Opus (WhatsApp voice notes,
/// meetings from the Linux app) through libogg and libopus (opusfile).
enum AudioLoader {
    enum LoadError: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): String(localized: "“\(name)” could not be read as audio.")
            }
        }
    }

    static let opusExtensions: Set<String> = ["ogg", "opus", "oga"]

    /// Mono Float32 samples at `rate`.
    static func samples(of url: URL, rate: Double) throws -> [Float] {
        if opusExtensions.contains(url.pathExtension.lowercased()), let decoded = try? opusSamples(of: url) {
            return resample(decoded, from: 48_000, to: rate)
        }
        return try avSamples(of: url, rate: rate)
    }

    /// 16 kHz mono, what every speech engine takes.
    static func speechSamples(of url: URL) throws -> [Float] { try samples(of: url, rate: 16_000) }

    /// Writes 48 kHz mono samples as Int16 little-endian, the core's staging format, for the AAC encoder.
    static func writeStaging(_ floats: [Float], to output: URL) throws {
        var data = Data(count: floats.count * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for (i, v) in floats.enumerated() { out[i] = Int16(littleEndian: Int16(max(-1, min(1, v)) * 32767)) }
        }
        try data.write(to: output)
    }

    private static func avSamples(of url: URL, rate: Double) throws -> [Float] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw LoadError.unreadable(url.lastPathComponent) }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: target)
        else { throw LoadError.unreadable(url.lastPathComponent) }
        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) / file.processingFormat.sampleRate * rate) + 1024)
        let inFrames: AVAudioFrameCount = 65_536
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inFrames),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(inFrames) * rate / file.processingFormat.sampleRate) + 4096)
        else { throw LoadError.unreadable(url.lastPathComponent) }
        var finished = false
        while !finished {
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                do {
                    inBuffer.frameLength = 0
                    try file.read(into: inBuffer, frameCount: inFrames)
                } catch { inputStatus.pointee = .endOfStream; return nil }
                if inBuffer.frameLength == 0 { inputStatus.pointee = .endOfStream; return nil }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if status == .error { throw LoadError.unreadable(url.lastPathComponent) }
            if let channel = outBuffer.floatChannelData?[0] { out.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength))) }
            finished = status == .endOfStream
            if outBuffer.frameLength == 0 && status != .haveData { finished = true }
        }
        return out
    }

    /// Ogg Opus decoded by opusfile at 48 kHz, downmixed to mono.
    private static func opusSamples(of url: URL) throws -> [Float] {
        var code: Int32 = 0
        guard let file = op_open_file(url.path, &code), code == 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        defer { op_free(file) }
        let channels = Int(op_channel_count(file, -1))
        guard channels > 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        var mono: [Float] = []
        mono.reserveCapacity(Int(max(0, op_pcm_total(file, -1))))
        var buffer = [Float](repeating: 0, count: 5760 * channels)
        while true {
            let frames = Int(op_read_float(file, &buffer, Int32(buffer.count), nil))
            if frames == 0 { break }
            if frames < 0 { throw LoadError.unreadable(url.lastPathComponent) }
            if channels == 1 {
                mono.append(contentsOf: buffer[0..<frames])
            } else {
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels { sum += buffer[i * channels + c] }
                    mono.append(sum / Float(channels))
                }
            }
        }
        return mono
    }

    /// Sample-rate conversion with AVAudioConverter, for the decoded Opus samples.
    private static func resample(_ input: [Float], from: Double, to: Double) -> [Float] {
        guard from != to, !input.isEmpty,
              let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: to, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(input.count)),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(input.count) * to / from) + 4096)
        else { return input }
        inBuffer.frameLength = AVAudioFrameCount(input.count)
        input.withUnsafeBufferPointer { inBuffer.floatChannelData![0].update(from: $0.baseAddress!, count: input.count) }
        var consumed = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return inBuffer
        }
        return Array(UnsafeBufferPointer(start: outBuffer.floatChannelData![0], count: Int(outBuffer.frameLength)))
    }
}
