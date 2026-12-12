import Foundation

/// Brings each track to the same speech loudness, as the original's export.rs:
/// one fixed gain per track from the 95th percentile of 50 ms RMS frames.
public enum SpeechLevel {
    /// About -18 dBFS: loud enough to listen to, with room for peaks.
    public static let target = 0.125
    /// Below this (about -55 dBFS) a track is silence or hiss and is left alone.
    public static let silent = 0.0018
    public static let maxBoostDB = 24.0
    public static let maxCutDB = -12.0
    public static let frameSamples = PCM.rate / 20

    /// Accumulates 50 ms RMS frames from a stream of samples.
    public struct Analyzer: Sendable {
        private var levels: [Double] = []
        private var sum = 0.0
        private var filled = 0
        public init() {}
        public mutating func add(_ samples: [Int16]) {
            for s in samples {
                let v = Double(s) / 32768
                sum += v * v
                filled += 1
                if filled == SpeechLevel.frameSamples {
                    levels.append((sum / Double(filled)).squareRoot())
                    sum = 0; filled = 0
                }
            }
        }
        /// The gain in dB, 0 when the track is silent or empty.
        public func gainDB() -> Double {
            guard !levels.isEmpty else { return 0 }
            let sorted = levels.sorted()
            let p95 = sorted[(sorted.count - 1) * 95 / 100]
            guard p95 >= SpeechLevel.silent else { return 0 }
            return min(max(20 * log10(SpeechLevel.target / p95), SpeechLevel.maxCutDB), SpeechLevel.maxBoostDB)
        }
    }

    public static func gainDB(of samples: [Int16]) -> Double {
        var a = Analyzer(); a.add(samples); return a.gainDB()
    }

    /// Applies `gainDB` and a soft limiter that keeps peaks under 0.9 full scale.
    public static func apply(gainDB: Double, to samples: [Int16]) -> [Float] {
        let gain = Float(pow(10, gainDB / 20))
        return samples.map { limit(Float($0) / 32768 * gain) }
    }

    public static func limit(_ x: Float) -> Float {
        let knee: Float = 0.9
        let a = abs(x)
        guard a > knee else { return x }
        // tanh keeps the curve continuous at the knee and below full scale.
        let over = tanhf((a - knee) / (1 - knee)) * (1 - knee) * 0.99
        return x < 0 ? -(knee + over) : knee + over
    }
}
