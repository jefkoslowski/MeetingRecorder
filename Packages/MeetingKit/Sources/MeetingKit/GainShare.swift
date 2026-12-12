import Foundation

/// Mixes several microphones into one by gain sharing, as the original's
/// audio.rs does: each block's gain follows that mic's share of the recent
/// power, so the mic someone speaks into dominates and the idle ones fade out.
public struct GainSharer: Sendable {
    /// How much of the last block's level carries over: about 50 ms of memory.
    static let smoothing = 0.6
    private var envelope: [Double]
    private var gains: [Double]

    public init(inputs: Int) {
        envelope = Array(repeating: 0, count: inputs)
        gains = Array(repeating: 1 / Double(inputs), count: inputs)
    }

    /// Mixes one block per input (shorter blocks read as silence after their end).
    public mutating func mix(_ blocks: [[Int16]]) -> [Int16] {
        let n = blocks.count
        let count = blocks.map(\.count).max() ?? 0
        guard n > 0, count > 0 else { return [] }
        for k in 0..<n {
            var power = 0.0
            for s in blocks[k] { let v = Double(s) / 32768; power += v * v }
            power /= Double(count)
            envelope[k] = Self.smoothing * envelope[k] + (1 - Self.smoothing) * power
        }
        let total = envelope.reduce(0, +) + 1e-12
        let target = envelope.map { $0 / total }
        var out = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            // Ramp from the last block's gains to this one's so no step is audible.
            let t = Double(i) / Double(count)
            var sum = 0.0
            for k in 0..<n where i < blocks[k].count {
                sum += Double(blocks[k][i]) * (gains[k] + (target[k] - gains[k]) * t)
            }
            out[i] = Int16(max(-32768, min(32767, sum.rounded())))
        }
        gains = target
        return out
    }
}
