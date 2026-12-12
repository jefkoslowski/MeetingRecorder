import Foundation

public struct Chapter: Codable, Equatable, Sendable {
    public var startMs: Int
    public var title: String
    public init(startMs: Int, title: String) { self.startMs = startMs; self.title = title }
    enum CodingKeys: String, CodingKey { case startMs = "start_ms", title }
}

/// The `.meeting-recorder` file inside every meeting folder: version 1 of the
/// original recorder's manifest, field for field, so either app reads the other's.
public struct Manifest: Equatable, Sendable {
    public static let fileExtension = "meeting-recorder"
    public static let appName = "meeting-recorder"
    public static let defaultYou = "You"
    public static let defaultRemote = "Remote"

    public var title: String
    public var startedAt: Int
    public var durationSecs: Int
    public var format: Format
    /// A language code, or "auto".
    public var language: String
    public var speakers: [String]
    public var labels: [String]
    public var imported: String?
    public var speakerCount: Int?
    public var model: String?
    public var chapters: [Chapter]
    public var chaptersBy: String?

    public init(
        title: String, startedAt: Int, durationSecs: Int = 0, format: Format = .mono,
        language: String = "auto", speakers: [String] = [Manifest.defaultYou, Manifest.defaultRemote],
        labels: [String] = [], imported: String? = nil, speakerCount: Int? = nil, model: String? = nil,
        chapters: [Chapter] = [], chaptersBy: String? = nil
    ) {
        self.title = title; self.startedAt = startedAt; self.durationSecs = durationSecs
        self.format = format; self.language = language; self.speakers = speakers; self.labels = labels
        self.imported = imported; self.speakerCount = speakerCount; self.model = model
        self.chapters = chapters; self.chaptersBy = chaptersBy
    }

    /// The manifest's JSON, laid out like serde_json's pretty printer so the
    /// original recorder reads and diffs it the same way.
    public func jsonData() throws -> Data {
        func str(_ v: String) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        }
        func opt(_ v: String?) throws -> String { try v.map(str) ?? "null" }
        func list(_ items: [String], indent: String) -> String {
            items.isEmpty ? "[]" : "[\n" + items.map { "\(indent)  \($0)" }.joined(separator: ",\n") + "\n\(indent)]"
        }
        let chapterItems = try chapters.map {
            "{\n      \"start_ms\": \($0.startMs),\n      \"title\": \(try str($0.title))\n    }"
        }
        let fields: [(String, String)] = [
            ("app", try str(Manifest.appName)), ("version", "1"), ("title", try str(title)),
            ("started_at", String(startedAt)), ("duration_secs", String(durationSecs)),
            ("format", try str(format.rawValue)), ("language", try str(language)),
            ("speakers", list(try speakers.map(str), indent: "  ")), ("labels", list(try labels.map(str), indent: "  ")),
            ("imported", try opt(imported)), ("speaker_count", speakerCount.map(String.init) ?? "null"),
            ("model", try opt(model)), ("chapters", list(chapterItems, indent: "  ")), ("chapters_by", try opt(chaptersBy)),
        ]
        let body = fields.map { "  \(try! str($0.0)): \($0.1)" }.joined(separator: ",\n")
        return Data("{\n\(body)\n}\n".utf8)
    }

    /// Reads a manifest; nil when it is not JSON or lacks `title` or `started_at`.
    public init?(jsonData data: Data) {
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let title = value["title"] as? String,
              let started = (value["started_at"] as? NSNumber)?.intValue
        else { return nil }
        func name(_ v: Any?, _ fallback: String) -> String {
            let t = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? fallback : t
        }
        let speakers: [String]
        if let legacy = value["speakers"] as? [String: Any] {
            // Before imports existed a recording kept {"you", "remote"}.
            speakers = [name(legacy["you"], Manifest.defaultYou), name(legacy["remote"], Manifest.defaultRemote)]
        } else if let list = value["speakers"] as? [Any] {
            speakers = list.enumerated().map { name($1, "Speaker \($0 + 1)") }
        } else {
            speakers = [Manifest.defaultYou, Manifest.defaultRemote]
        }
        let chapters: [Chapter] = (value["chapters"] as? [[String: Any]] ?? []).compactMap {
            guard let ms = ($0["start_ms"] as? NSNumber)?.intValue, let t = $0["title"] as? String else { return nil }
            return Chapter(startMs: ms, title: t)
        }
        self.init(
            title: title, startedAt: started,
            durationSecs: (value["duration_secs"] as? NSNumber)?.intValue ?? 0,
            format: Format(key: value["format"] as? String ?? "mono"),
            language: value["language"] as? String ?? "auto",
            speakers: speakers,
            labels: (value["labels"] as? [Any])?.compactMap { $0 as? String } ?? [],
            imported: value["imported"] as? String,
            speakerCount: (value["speaker_count"] as? NSNumber)?.intValue,
            model: value["model"] as? String,
            chapters: chapters,
            chaptersBy: value["chapters_by"] as? String
        )
    }

    /// Where the manifest of `title` lives inside `directory`.
    public static func url(in directory: URL, title: String) -> URL {
        directory.appendingPathComponent("\(Naming.safeName(title)).\(fileExtension)")
    }

    /// Writes the manifest into `directory`, replacing one under another name.
    @discardableResult
    public func write(in directory: URL) throws -> URL {
        let target = Manifest.url(in: directory, title: title)
        if let old = Manifest.find(in: directory), old != target { try? FileManager.default.removeItem(at: old) }
        try jsonData().write(to: target, options: .atomic)
        return target
    }

    public static func find(in directory: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == fileExtension }
    }

    /// Reads a meeting from a manifest file or its folder; a folder without one
    /// is read from its `YYYYMMDDHHMM name` and files.
    public static func open(_ url: URL, calendar: Calendar = .current) -> (directory: URL, manifest: Manifest)? {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let directory = isDir.boolValue ? url : url.deletingLastPathComponent()
        let file = isDir.boolValue ? find(in: url) : url
        if let file, let data = try? Data(contentsOf: file), let manifest = Manifest(jsonData: data) {
            return (directory, manifest)
        }
        return fromFolder(directory, calendar: calendar).map { (directory, $0) }
    }

    static func fromFolder(_ directory: URL, calendar: Calendar) -> Manifest? {
        let name = directory.lastPathComponent
        guard let space = name.firstIndex(of: " ") else { return nil }
        let stamp = String(name[..<space]), title = String(name[name.index(after: space)...])
        guard stamp.count == 12, stamp.allSatisfy(\.isASCII), stamp.allSatisfy(\.isNumber) else { return nil }
        let n = stamp.map { Int(String($0))! }
        func num(_ r: Range<Int>) -> Int { n[r].reduce(0) { $0 * 10 + $1 } }
        guard let date = calendar.date(from: DateComponents(
            year: num(0..<4), month: num(4..<6), day: num(6..<8), hour: num(8..<10), minute: num(10..<12)))
        else { return nil }
        let separate = FileManager.default.fileExists(atPath: directory.appendingPathComponent("mic.m4a").path)
            || FileManager.default.fileExists(atPath: directory.appendingPathComponent("mic.ogg").path)
        return Manifest(title: title, startedAt: Int(date.timeIntervalSince1970), format: separate ? .separate : .mono)
    }

    /// The people in the meeting, each once, in the order of `speakers`.
    public var people: [String] {
        var seen: [String] = []
        for s in speakers where !seen.contains(s) { seen.append(s) }
        return seen
    }
}
