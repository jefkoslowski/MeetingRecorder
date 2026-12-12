import Foundation

public enum Meter {
    /// How many readings a wave keeps: 150 at 50 per second, three seconds.
    public static let history = 150
    static let floorDB = -60.0

    /// Maps a linear peak to 0...1 on a -60 dB...0 dB scale.
    public static func level(peak: Float) -> Double {
        guard peak > 0 else { return 0 }
        return min(max(1 - 20 * log10(Double(peak)) / floorDB, 0), 1)
    }

    public static func peak(of samples: UnsafeBufferPointer<Int16>) -> Float {
        var top: Int32 = 0
        for s in samples { top = max(top, abs(Int32(s))) }
        return Float(top) / 32768
    }
}

/// A fixed-length ring of meter readings, oldest first when read.
public struct WaveHistory: Sendable, Equatable {
    public private(set) var values: [Double]
    public init(capacity: Int = Meter.history) { values = Array(repeating: 0, count: capacity) }
    public mutating func push(_ v: Double) { values.removeFirst(); values.append(v) }
    public mutating func clear() { values = Array(repeating: 0, count: values.count) }
}
