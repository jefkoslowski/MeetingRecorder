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
        guard error == nil, let data = out.floatChannelData?[0] else { return [] }
        return (0..<Int(out.frameLength)).map { Int16(max(-1, min(1, data[$0])) * 32767) }
    }
}

/// Holds state an `AVAudioConverter` input block touches. The block is `@Sendable` but runs synchronously inside
/// `convert`, on the calling thread, so the state is never shared.
final class ConverterInputState<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
