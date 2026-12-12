import Foundation

public enum TrackKind: String, Codable, Sendable { case mic, computer }

public struct TrackInfo: Codable, Equatable, Sendable {
    public var kind: TrackKind
    /// The raw file name inside the session folder.
    public var file: String
    public var deviceName: String
    public init(kind: TrackKind, file: String, deviceName: String) {
        self.kind = kind; self.file = file; self.deviceName = deviceName
    }
}

/// What the app writes next to the raw tracks so that, after a crash, the next
/// launch can still turn them into a meeting.
public struct SessionRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var startedAt: Date
    public var format: Format
    public var language: String
    public var tracks: [TrackInfo]
    /// The process that owns the session; a session whose process is gone is orphaned.
    public var pid: Int32
    public init(id: String = UUID().uuidString, title: String, startedAt: Date, format: Format,
                language: String, tracks: [TrackInfo], pid: Int32) {
        self.id = id; self.title = title; self.startedAt = startedAt; self.format = format
        self.language = language; self.tracks = tracks; self.pid = pid
    }
}

/// The folder of in-progress recordings (in Application Support).
public struct SessionStore: Sendable {
    public static let recordFile = "session.json"
    public let root: URL
    public init(root: URL) { self.root = root }

    public func directory(of record: SessionRecord) -> URL { root.appendingPathComponent(record.id, isDirectory: true) }

    public func create(_ record: SessionRecord) throws -> URL {
        let dir = directory(of: record)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try save(record)
        return dir
    }

    public func save(_ record: SessionRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: directory(of: record).appendingPathComponent(Self.recordFile), options: .atomic)
    }

    public func remove(_ record: SessionRecord) { try? FileManager.default.removeItem(at: directory(of: record)) }

    /// Sessions left behind by a process that is no longer running, oldest first.
    public func orphans(isAlive: (Int32) -> Bool) -> [SessionRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> SessionRecord? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(Self.recordFile)),
                  let record = try? decoder.decode(SessionRecord.self, from: data), !isAlive(record.pid)
            else { return nil }
            return record
        }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Seconds recorded: the longest track.
    public func duration(of record: SessionRecord) -> Int {
        let dir = directory(of: record)
        let frames = record.tracks.map { RawTrackReader.frameCount(of: dir.appendingPathComponent($0.file)) }.max() ?? 0
        return frames / PCM.rate
    }
}
