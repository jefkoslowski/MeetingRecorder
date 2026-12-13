import AVFoundation
import Foundation

/// Reads an audio file once and keeps one peak per 50 ms (the core's `waveform`), so a long meeting
/// draws from a few tens of thousands of numbers instead of its samples.
enum WaveformLoader {
    static func peaks(of url: URL) async -> [Float] {
        await Task.detached(priority: .utility) { read(url) }.value
    }

    private static func read(_ url: URL) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let format = file.processingFormat
        // A multiple of the peak length, so no block of a read straddles two peaks, kept small (~2 s) to limit temporary buffers.
        let block = AVAudioFrameCount(Core.framesPerPeak * 40)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { return [] }
        var all: [Float] = []
        while file.framePosition < file.length {
            if Task.isCancelled { return [] }
            do { try file.read(into: buffer, frameCount: block) } catch { break }
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            var merged: [Float] = []
            for c in 0..<Int(format.channelCount) {
                let part = Core.blockPeaks(UnsafeBufferPointer(start: channels[c], count: Int(buffer.frameLength)))
                merged = merged.isEmpty ? part : zip(merged, part).map { max($0, $1) }
            }
            all += merged
        }
        return all
    }
}
