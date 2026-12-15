@preconcurrency import AVFoundation

/// Converts whatever a device delivers to mono Int16 at 48 kHz.
final class PCMConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private var outputBuffer: AVAudioPCMBuffer?

    init?(from format: AVAudioFormat) {
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: format, to: out)
        else { return nil }
        // Without this, converting several channels to one keeps only the first.
        conv.downmix = true
        output = out; converter = conv
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        let out: AVAudioPCMBuffer
        if let existing = outputBuffer, existing.frameCapacity >= capacity {
            existing.frameLength = 0
            out = existing
        } else {
            guard let created = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
            outputBuffer = created
            out = created
        }
        let supplied = ConverterInputState(false)
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied.value { status.pointee = .noDataNow; return nil }
            supplied.value = true; status.pointee = .haveData; return buffer
        }
        guard error == nil else { return [] }
        return Self.samples(of: out)
    }

    /// Everything the converter still holds back, as if the input had ended. A conversion keeps some frames back until
    /// more input arrives, so without this the last milliseconds before a stop never reach the track. Call it once, when no
    /// more buffers will come.
    func flush() -> [Int16] {
        guard let out = outputBuffer ?? AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4_096) else { return [] }
        var samples: [Int16] = []
        // Each call fills at most one output buffer; `.haveData` with frames means more may remain.
        while true {
            out.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, status in status.pointee = .endOfStream; return nil }
            guard error == nil else { break }
            samples += Self.samples(of: out)
            guard status == .haveData, out.frameLength > 0 else { break }
        }
        return samples
    }

    private static func samples(of buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let data = buffer.floatChannelData?[0] else { return [] }
        return (0..<Int(buffer.frameLength)).map { Int16(max(-1, min(1, data[$0])) * 32767) }
    }
}

/// Holds state an `AVAudioConverter` input block touches. The block is `@Sendable` but runs synchronously inside
/// `convert`, on the calling thread, so the state is never shared.
final class ConverterInputState<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
