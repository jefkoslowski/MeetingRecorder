@preconcurrency import AVFoundation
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
        if opusExtensions.contains(url.pathExtension.lowercased()), let decoded = try? opusSamples(of: url, rate: rate) {
            return decoded
        }
        return try avSamples(of: url, rate: rate)
    }

    /// 16 kHz mono, what every speech engine takes.
    static func speechSamples(of url: URL) throws -> [Float] { try samples(of: url, rate: 16_000) }

    /// Streams an Ogg Opus file directly to 48 kHz mono Int16 little-endian staging on disk, returning total frames.
    static func streamOpusToStaging(from url: URL, to output: URL) throws -> Int {
        var code: Int32 = 0
        guard let file = op_open_file(url.path, &code), code == 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        defer { op_free(file) }
        let channels = Int(op_channel_count(file, -1))
        guard channels > 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        guard FileManager.default.createFile(atPath: output.path, contents: nil),
              let handle = FileHandle(forWritingAtPath: output.path)
        else { throw LoadError.unreadable(url.lastPathComponent) }
        defer { try? handle.close() }
        let chunkFrames = 5760
        var buffer = [Float](repeating: 0, count: chunkFrames * channels)
        var bytes = Data(capacity: chunkFrames * 2)
        var totalFrames = 0
        while true {
            let frames = Int(op_read_float(file, &buffer, Int32(buffer.count), nil))
            if frames == 0 { break }
            if frames < 0 { throw LoadError.unreadable(url.lastPathComponent) }
            bytes.count = frames * 2
            bytes.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: Int16.self)
                if channels == 1 {
                    for i in 0..<frames { out[i] = Int16(littleEndian: Int16(max(-1, min(1, buffer[i])) * 32767)) }
                } else {
                    for i in 0..<frames {
                        var sum: Float = 0
                        for c in 0..<channels { sum += buffer[i * channels + c] }
                        out[i] = Int16(littleEndian: Int16(max(-1, min(1, sum / Float(channels))) * 32767))
                    }
                }
            }
            try handle.write(contentsOf: bytes)
            totalFrames += frames
        }
        return totalFrames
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
            outBuffer.frameLength = 0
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

    /// Ogg Opus decoded by opusfile at 48 kHz, downmixed to mono and resampled in small chunks so a long
    /// recording never holds both 48 kHz and 16 kHz full-file buffers in memory at once.
    private static func opusSamples(of url: URL, rate: Double) throws -> [Float] {
        var code: Int32 = 0
        guard let file = op_open_file(url.path, &code), code == 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        defer { op_free(file) }
        let channels = Int(op_channel_count(file, -1))
        guard channels > 0 else { throw LoadError.unreadable(url.lastPathComponent) }
        let chunkFrames = 5760
        let raw = ConverterInputState([Float](repeating: 0, count: chunkFrames * channels))
        let estimated = Int(max(0, op_pcm_total(file, -1)))

        if rate == 48_000 {
            var mono: [Float] = []
            mono.reserveCapacity(estimated)
            while true {
                let frames = Int(op_read_float(file, &raw.value, Int32(raw.value.count), nil))
                if frames == 0 { break }
                if frames < 0 { throw LoadError.unreadable(url.lastPathComponent) }
                if channels == 1 {
                    mono.append(contentsOf: raw.value[0..<frames])
                } else {
                    for i in 0..<frames {
                        var sum: Float = 0
                        for c in 0..<channels { sum += raw.value[i * channels + c] }
                        mono.append(sum / Float(channels))
                    }
                }
            }
            return mono
        }

        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(chunkFrames)),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(chunkFrames) * rate / 48_000) + 1024)
        else { throw LoadError.unreadable(url.lastPathComponent) }

        var out: [Float] = []
        out.reserveCapacity(Int(Double(estimated) * rate / 48_000) + 1024)
        let readFailed = ConverterInputState(false)
        let opus = ConverterInputState(file)
        var finished = false
        while !finished {
            outBuffer.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                let frames = Int(op_read_float(opus.value, &raw.value, Int32(raw.value.count), nil))
                if frames == 0 { inputStatus.pointee = .endOfStream; return nil }
                if frames < 0 { readFailed.value = true; inputStatus.pointee = .endOfStream; return nil }
                inBuffer.frameLength = AVAudioFrameCount(frames)
                if let dest = inBuffer.floatChannelData?[0] {
                    if channels == 1 {
                        raw.value.withUnsafeBufferPointer { dest.update(from: $0.baseAddress!, count: frames) }
                    } else {
                        for i in 0..<frames {
                            var sum: Float = 0
                            for c in 0..<channels { sum += raw.value[i * channels + c] }
                            dest[i] = sum / Float(channels)
                        }
                    }
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if readFailed.value || status == .error { throw LoadError.unreadable(url.lastPathComponent) }
            if let channel = outBuffer.floatChannelData?[0], outBuffer.frameLength > 0 {
                out.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
            }
            finished = status == .endOfStream || (outBuffer.frameLength == 0 && status != .haveData)
        }
        return out
    }
}
