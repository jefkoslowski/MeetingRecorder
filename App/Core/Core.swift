import AudioEncoder
import CCore
import Foundation

/// The edge between Swift and the Rust core (core/src/ffi.rs). Only this file calls the C interface.
/// A Rust panic is caught on the Rust side; here it is only read and logged.
enum Core {
    // MARK: Types shared with the core (JSON)

    enum Format: String, CaseIterable, Codable, Sendable { case mono, stereo, separate }
    enum TrackKind: String, Codable, Sendable { case mic, computer }

    struct TrackInfo: Codable, Equatable, Sendable {
        var kind: TrackKind
        var file: String
        var deviceName: String
        enum CodingKeys: String, CodingKey { case kind, file, deviceName = "device_name" }
    }

    struct SessionRecord: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var title: String
        var startedAt: Int
        var format: Format
        var language: String
        var tracks: [TrackInfo]
        var pid: Int32
        enum CodingKeys: String, CodingKey { case id, title, startedAt = "started_at", format, language, tracks, pid }
    }

    struct ExportPlan: Decodable, Sendable {
        var folder: String
        var staging: String
        var workDir: String
        var jobs: [Job]
        enum CodingKeys: String, CodingKey { case folder, staging, workDir = "work_dir", jobs }
        struct Job: Decodable, Sendable {
            var input: String, output: String, channels: Int, codec: EncodeJob.Codec, bitrate: Int
        }
    }

    enum ExportFailure: Error, LocalizedError {
        case nothingRecorded
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .nothingRecorded: String(localized: "Nothing was recorded.")
            case .failed(let m): m
            }
        }
    }

    // MARK: Plumbing

    private static func text(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { mc_free(p) }
        return String(cString: p)
    }

    /// Runs a core call and logs any panic the core caught while it ran. The call already returned its safe fallback.
    @discardableResult private static func run<T>(_ call: () -> T) -> T {
        let result = call()
        if let message = text(mc_take_panic()), !message.isEmpty { NSLog("Core panic caught at the boundary: %@", message) }
        return result
    }

    /// Seconds on the monotonic clock every track call uses.
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Pure helpers

    static func formatElapsed(_ seconds: Int) -> String { run { text(mc_format_elapsed(Int64(seconds))) } ?? "" }
    static func meterLevel(peak: Float) -> Double { mc_meter_level(peak) }

    struct Microphone: Equatable, Sendable, Identifiable, Hashable {
        /// The Core Audio device UID.
        var id: String
        var name: String
    }

    /// The microphone ids to record: the chosen ones present, else the default, else the first.
    static func pickMics(present: [Microphone], defaultID: String?, chosen: [String]?) -> [String] {
        struct Request: Encodable { var present: [String]; var `default`: String?; var chosen: [String]? }
        guard let json = try? JSONEncoder().encode(Request(present: present.map(\.id), default: defaultID, chosen: chosen)),
              let out = run({ text(mc_pick_mics(String(decoding: json, as: UTF8.self))) })
        else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(out.utf8))) ?? []
    }

    /// The transcript language codes ("auto" first).
    static var languages: [String] {
        run { text(mc_languages()) }.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? ["auto"]
    }

    // MARK: Wave history

    /// A fixed-length ring of readings, kept by the core.
    final class Wave: @unchecked Sendable {
        static let capacity = 150
        private let handle: OpaquePointer?
        init() { handle = mc_wave_new(Self.capacity) }
        deinit { mc_wave_free(handle) }
        func push(_ value: Double) { mc_wave_push(handle, value) }
        var values: [Double] {
            var out = [Double](repeating: 0, count: Self.capacity)
            let n = out.withUnsafeMutableBufferPointer { mc_wave_copy(handle, $0.baseAddress, Self.capacity) }
            return Array(out.prefix(n))
        }
    }

    // MARK: Capture-side track

    /// One input: it meters always and writes between `begin` and `end`.
    final class Track: @unchecked Sendable {
        private let handle: OpaquePointer?
        init() { handle = mc_track_new(Core.now) }
        deinit { mc_track_free(handle) }

        /// `capturedAt`: when the last sample was captured, on the `Core.now` clock.
        func receive(_ samples: [Int16], capturedAt: Double) {
            samples.withUnsafeBufferPointer { mc_track_receive(handle, $0.baseAddress, $0.count, Core.now, capturedAt) }
        }
        func tick() { mc_track_tick(handle, Core.now) }
        func begin(file: URL) -> Bool { mc_track_begin(handle, file.path, Core.now) }
        func rearm() { mc_track_rearm(handle) }
        func setPaused(_ paused: Bool) { mc_track_set_paused(handle, paused, Core.now) }
        func end() { mc_track_end(handle) }
        func takePeak() -> Float { mc_track_take_peak(handle) }
        func silent(for seconds: Double) -> Bool { mc_track_silent_for(handle, seconds, Core.now) }
    }

    // MARK: Sessions

    static func createSession(root: URL, record: SessionRecord) -> URL? {
        guard let json = try? JSONEncoder().encode(record), let jsonText = String(data: json, encoding: .utf8) else { return nil }
        return run { text(mc_session_create(root.path, jsonText)) }.map { URL(fileURLWithPath: $0) }
    }

    static func removeSession(root: URL, id: String) { run { mc_session_remove(root.path, id) } }

    /// Removes what an interrupted save left in the meetings folder under a hidden name.
    static func discardExport(meetingsRoot: URL, id: String) { run { mc_export_discard(meetingsRoot.path, id) } }

    static func orphans(root: URL) -> [SessionRecord] {
        guard let json = run({ text(mc_session_orphans(root.path)) }) else { return [] }
        return (try? JSONDecoder().decode([SessionRecord].self, from: Data(json.utf8))) ?? []
    }

    static func duration(root: URL, of record: SessionRecord) -> Int {
        guard let json = try? JSONEncoder().encode(record), let jsonText = String(data: json, encoding: .utf8) else { return 0 }
        return Int(run { mc_session_duration(root.path, jsonText) })
    }

    // MARK: Export

    /// Plans the export in the core, encodes each job with Apple's encoders, and returns the meeting folder, built under a hidden name and renamed only when complete.
    /// The session folder is left in place; the caller removes it after this returns.
    static func export(record: SessionRecord, sessionDirectory: URL, meetingsRoot: URL) throws -> URL {
        let json = try JSONEncoder().encode(record)
        let offset = Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(record.startedAt))))
        let answer = run {
            text(mc_export_prepare(String(decoding: json, as: UTF8.self), sessionDirectory.path, meetingsRoot.path, offset))
        } ?? #"{"error":"internal"}"#
        let data = Data(answer.utf8)
        if let failure = try? JSONDecoder().decode([String: String].self, from: data), let error = failure["error"] {
            throw error == "nothing_recorded" ? ExportFailure.nothingRecorded : ExportFailure.failed(error)
        }
        let plan = try JSONDecoder().decode(ExportPlan.self, from: data)
        do {
            for job in plan.jobs {
                try AudioEncoder.encode(EncodeJob(input: job.input, output: job.output, channels: job.channels, codec: job.codec, bitrate: job.bitrate))
            }
        } catch {
            try? FileManager.default.removeItem(atPath: plan.staging)
            try? FileManager.default.removeItem(atPath: plan.workDir)
            throw ExportFailure.failed(error.localizedDescription)
        }
        try? FileManager.default.removeItem(atPath: plan.workDir)
        guard let done = run({ text(mc_export_finish(plan.staging, plan.folder)) }) else {
            try? FileManager.default.removeItem(atPath: plan.staging)
            throw ExportFailure.failed(String(localized: "The meeting folder could not be completed."))
        }
        return URL(fileURLWithPath: done)
    }
}
