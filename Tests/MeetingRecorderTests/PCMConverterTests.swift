import AVFoundation
import Testing

// Intent: capture converts whatever a device delivers to mono Int16 at 48 kHz, one buffer after another,
// and the strict-concurrency fix of its input block leaves that unchanged.
@Suite struct PCMConverterTests {
    private func stereoTone(rate: Double, frames: Int, left: Float, right: Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buffer.floatChannelData![0][i] = left
            buffer.floatChannelData![1][i] = right
        }
        return buffer
    }

    @Test func stereo44kHzBecomesMono48kHzAndTheHeldBackFramesComeBackOnLaterCalls() throws {
        let input = stereoTone(rate: 44_100, frames: 44_100, left: 0.5, right: 0.5)
        let converter = try #require(PCMConverter(from: input.format))
        // The converter holds back frames at first (measured: 44,564 of 48,000) and returns them on later calls,
        // capped at the output buffer's capacity of 48,064.
        let first = converter.convert(input)
        #expect(first.count == 44_564)
        // Constant 0.5 in both channels stays 0.5 after downmix: 0.5 * 32767.
        #expect(abs(Int(first[first.count / 2]) - 16_383) < 200)
        var total = first.count
        for _ in 0..<4 {
            let next = converter.convert(input)
            #expect(next.count == 48_064, "the backlog drains instead of growing")
            total += next.count
        }
        // 5 seconds in: what is missing is only what is still held back, less than the first call's shortfall.
        #expect(5 * 48_000 - total > 0 && 5 * 48_000 - total < 3_436)
    }

    struct Device: Sendable, CustomTestStringConvertible {
        let rate: Double
        let channels: AVAudioChannelCount
        let frames: Int
        var testDescription: String { "\(Int(rate)) Hz, \(channels) channel(s), \(frames)-frame buffers" }
    }

    // Intent: when a recording stops, the frames the converter still holds back are returned, so the saved audio is as long
    // as the input. Devices: a 44.1 kHz output and a Bluetooth headset's 16 kHz microphone, each in buffers of 100 ms.
    @Test(arguments: [Device(rate: 44_100, channels: 2, frames: 4_410), Device(rate: 16_000, channels: 1, frames: 1_600)])
    func flushReturnsWhatWasHeldBackSoTheOutputIsAsLongAsTheInput(device: Device) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: device.rate, channels: device.channels, interleaved: false)!
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(device.frames))!
        input.frameLength = AVAudioFrameCount(device.frames)
        for channel in 0..<Int(device.channels) { for i in 0..<device.frames { input.floatChannelData![channel][i] = 0.5 } }
        let converter = try #require(PCMConverter(from: format))
        var streamed = 0
        for _ in 0..<10 { streamed += converter.convert(input).count }
        #expect(streamed < 48_000, "the converter holds frames back while the input flows")
        let tail = converter.flush()
        // Ten buffers of 100 ms are one second: 48,000 frames at 48 kHz.
        #expect(streamed + tail.count == 48_000)
        // The held-back frames are the input's sound, not padding: 0.5 is 16,383.
        try #require(!tail.isEmpty)
        let median = Int(tail.sorted()[tail.count / 2])
        #expect(abs(median - 16_383) < 1_000)
    }

    @Test func downmixAveragesChannelsInsteadOfKeepingTheFirst() throws {
        let input = stereoTone(rate: 48_000, frames: 48_000, left: 0.8, right: 0)
        let converter = try #require(PCMConverter(from: input.format))
        let out = converter.convert(input)
        let middle = out[out.count / 2]
        #expect(abs(Int(middle) - 13_107) < 300, "0.8 on one channel and silence on the other averages to 0.4")
    }
}
