import Foundation

public struct Microphone: Equatable, Sendable, Identifiable, Hashable {
    /// The Core Audio device UID.
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public enum MicrophoneChoice {
    /// The microphones to record: the chosen ones that are present, else the default
    /// one, else the first. An explicitly empty choice records none.
    public static func pick(present: [Microphone], defaultID: String?, chosen: [String]?) -> [String] {
        if let chosen, chosen.isEmpty { return [] }
        let picked = present.filter { (chosen ?? []).contains($0.id) }.map(\.id)
        if !picked.isEmpty { return picked }
        let fallback = present.first { $0.id == defaultID } ?? present.first
        return fallback.map { [$0.id] } ?? []
    }
}

/// The transcript languages the ready view offers; "auto" detects.
public enum Languages {
    public static let all: [String] = ["auto", "en", "nl", "de", "fr", "es", "it", "pt"]
}
