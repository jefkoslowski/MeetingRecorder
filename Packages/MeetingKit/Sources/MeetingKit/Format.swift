import Foundation

/// How the audio of a meeting is laid out in its folder. Keys match the
/// original recorder's manifest ("mono", "stereo", "separate").
public enum Format: String, CaseIterable, Codable, Sendable, Identifiable {
    case mono, stereo, separate

    public var id: String { rawValue }

    /// Decodes a manifest key; unknown keys read as mono, like the original.
    public init(key: String) { self = Format(rawValue: key) ?? .mono }
}

/// The recording rate and layout shared by every raw track: signed 16-bit
/// little-endian mono at 48 kHz. 20 ms chunks match the original's cadence.
public enum PCM {
    public static let rate = 48_000
    public static let chunkFrames = rate / 50
    public static let bytesPerFrame = 2
}
