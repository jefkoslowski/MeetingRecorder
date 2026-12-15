import AVFoundation
import Synchronization
import Testing

// Intent: when a recording stops, the capture hands its track the frames the converter still held back, after every
// buffer before them and with nothing after them, so the saved audio is as long as the input.
@Suite struct CaptureFeedTests {
    final class Delivered: Sendable {
        let counts = Mutex<[Int]>([])
    }

    @Test func finishDeliversTheHeldBackFramesLastAndNothingAfterThem() throws {
        // A 44.1 kHz stereo device in buffers of 100 ms.
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410)!
        input.frameLength = 4_410
        for channel in 0..<2 { for i in 0..<4_410 { input.floatChannelData![channel][i] = 0.5 } }
        let delivered = Delivered()
        let feed = CaptureFeed { samples, _ in delivered.counts.withLock { $0.append(samples.count) } }
        for _ in 0..<10 { feed.receive(input, hostTime: 0) }
        feed.finish()
        // The device's thread can still deliver a buffer after the stop, and the capture can be stopped twice.
        feed.receive(input, hostTime: 0)
        feed.finish()
        let counts = delivered.counts.withLock { $0 }
        #expect(counts.count == 11, "ten buffers, then the held-back frames, then nothing")
        // Ten buffers of 100 ms are one second: 48,000 frames at 48 kHz.
        #expect(counts.reduce(0, +) == 48_000)
    }
}
