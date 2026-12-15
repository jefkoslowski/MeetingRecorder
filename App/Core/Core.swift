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
        /// What the user wants their own side called in this meeting; the core's default when nil.
        var youName: String?
        enum CodingKeys: String, CodingKey { case id, title, startedAt = "started_at", format, language, tracks, pid, youName = "you_name" }
    }

    struct ExportPlan: Decodable, Sendable {
        var folder: String
        var staging: String
        var workDir: String
        var jobs: [Job]
        /// How `webcam.mp4` is made in the staging folder; nil when no camera was recorded.
        var webcam: VideoPlan?
        enum CodingKeys: String, CodingKey { case folder, staging, workDir = "work_dir", jobs, webcam }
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

    // MARK: Languages and speech models

    struct Language: Decodable, Equatable, Hashable, Sendable, Identifiable {
        var code: String
        var label: String
        var id: String { code }
    }

    /// The picker's languages: the original's built-in list ("auto" first), then the ones added in Settings (codes or English names).
    static func languages(added: [String] = []) -> [Language] {
        guard let json = try? JSONEncoder().encode(added),
              let out = run({ text(mc_language_list(String(decoding: json, as: UTF8.self))) })
        else { return [] }
        return (try? JSONDecoder().decode([Language].self, from: Data(out.utf8))) ?? []
    }

    /// The code of a language given by code or English name; nil when whisper does not know it.
    static func resolveLanguage(_ name: String) -> String? {
        run { text(mc_language_resolve(name)) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    enum EngineKind: String, CaseIterable, Codable, Sendable { case whisper, apple, parakeet }

    /// Whether an engine's own language list has the code; Apple's list comes from the system, not the core.
    static func supports(_ engine: EngineKind, language code: String) -> Bool {
        switch engine {
        case .whisper, .parakeet: run { mc_engine_supports(engine.rawValue, code) }
        case .apple: true
        }
    }

    struct WhisperModel: Decodable, Equatable, Hashable, Sendable, Identifiable {
        var name: String
        var sizeMB: Int
        var sha256: String
        var file: String
        var url: String
        var aheads: String
        var englishOnly: Bool
        var id: String { name }
        enum CodingKeys: String, CodingKey { case name, sizeMB = "size_mb", sha256, file, url, aheads, englishOnly = "english_only" }
    }

    static let whisperModels: [WhisperModel] = {
        run { text(mc_whisper_models()) }.flatMap { try? JSONDecoder().decode([WhisperModel].self, from: Data($0.utf8)) } ?? []
    }()
    static let defaultWhisperModel = "large-v3-turbo"

    // MARK: Transcription

    struct EngineWord: Codable, Sendable {
        var text: String
        var startMs: Int64
        var endMs: Int64
        var noSpeech: Float = 0
        var segment: Int = 0
        enum CodingKeys: String, CodingKey { case text, startMs = "start_ms", endMs = "end_ms", noSpeech = "no_speech", segment }
    }

    struct Segment: Codable, Sendable, Equatable {
        var startMs: Int64
        var endMs: Int64
        var speaker: String
        var text: String
        enum CodingKeys: String, CodingKey { case startMs = "start_ms", endMs = "end_ms", speaker, text }
    }

    struct TranscriptInfo: Decodable, Sendable {
        var empty: Bool
        var order: [Int]
        var shares: [Double]
        var kinds: [String]
        /// Whether the speaker model has anything to hear on a side.
        var voice: [Bool]
        var durationSecs: Int
        enum CodingKeys: String, CodingKey { case empty, order, shares, kinds, voice, durationSecs = "duration_secs" }
    }

    /// Where a meeting's audio is: a recording's two sides, or one file (an import).
    enum Sources: Sendable {
        case call(mic: URL?, computer: URL?)
        case single(URL)
    }

    static func sources(of folder: URL) -> Sources? {
        guard let out = run({ text(mc_tx_sources(folder.path)) }), !out.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] else { return nil }
        if let call = object["call"] as? [String: Any] {
            return .call(mic: (call["mic"] as? String).map { URL(fileURLWithPath: $0) }, computer: (call["computer"] as? String).map { URL(fileURLWithPath: $0) })
        }
        if let single = object["single"] as? [String: Any], let file = single["file"] as? String { return .single(URL(fileURLWithPath: file)) }
        return nil
    }

    /// Creates the folder and manifest of an imported file. `speakers` 0 is automatic.
    static func createImport(root: URL, title: String, startedAt: Int, fileName: String, language: String, speakers: Int, durationSecs: Int) -> URL? {
        let offset = Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(startedAt))))
        return run { text(mc_import_create(root.path, title, Int64(startedAt), offset, fileName, language, Int32(speakers), Int64(durationSecs))) }.map { URL(fileURLWithPath: $0) }
    }

    /// One transcription in progress, held by the core: levelled tracks, stretches with sound, who spoke them, the lines so far.
    final class Transcription: @unchecked Sendable {
        private let handle: OpaquePointer?
        let info: TranscriptInfo

        /// A recording's two sides, 16 kHz mono each (either may be empty).
        init(mic: [Float], computer: [Float]) {
            handle = mic.withUnsafeBufferPointer { m in computer.withUnsafeBufferPointer { c in mc_tx_call(m.baseAddress, m.count, c.baseAddress, c.count) } }
            info = Self.readInfo(handle)
        }
        /// One imported file, 16 kHz mono.
        init(imported track: [Float]) {
            handle = track.withUnsafeBufferPointer { mc_tx_imported($0.baseAddress, $0.count) }
            info = Self.readInfo(handle)
        }
        deinit { mc_tx_free(handle) }

        private static func readInfo(_ handle: OpaquePointer?) -> TranscriptInfo {
            let json = Core.run { Core.text(mc_tx_info(handle)) } ?? "{}"
            return (try? JSONDecoder().decode(TranscriptInfo.self, from: Data(json.utf8)))
                ?? TranscriptInfo(empty: true, order: [], shares: [], kinds: [], voice: [], durationSecs: 0)
        }

        /// What the speaker model hears of a side (`voice`) or the glued stretches the engine transcribes.
        func audio(side: Int, voice: Bool) -> [Float] {
            let which: Int32 = voice ? 0 : 1
            let n = mc_tx_audio(handle, side, which, nil, 0)
            guard n > 0 else { return [] }
            return [Float](unsafeUninitializedCapacity: n) { buffer, count in
                count = mc_tx_audio(handle, side, which, buffer.baseAddress, n)
            }
        }

        /// Raw stretches (start ms, end ms, speaker id) from the speaker model; nil when it failed. `speakers` fixes the people of an import (0 automatic, 1 skips the model).
        func setVoices(side: Int, raw: [(Int64, Int64, Int32)]?, speakers: Int = 0) {
            var text = ""
            if let raw {
                text = "[" + raw.map { "[\($0.0),\($0.1),\($0.2)]" }.joined(separator: ",") + "]"
            }
            Core.run { mc_tx_set_voices(handle, side, text, Int32(speakers)) }
        }

        /// "Speaker: text" for a line the engine just produced, with times in the glued audio.
        func liveLine(side: Int, startMs: Int64, endMs: Int64, text: String) -> String? {
            Core.run { Core.text(mc_tx_live_line(handle, side, startMs, endMs, text)) }
        }

        @discardableResult func add(words: [EngineWord], side: Int) -> Bool {
            guard let json = try? JSONEncoder().encode(words) else { return false }
            return Core.run { mc_tx_add_words(handle, side, String(decoding: json, as: UTF8.self)) }
        }

        /// The transcript as the core's JSON, and decoded.
        func finish(language: String) -> (json: String, segments: [Segment], language: String) {
            let json = Core.run { Core.text(mc_tx_finish(handle, language)) } ?? "{}"
            struct Out: Decodable { var segments: [Segment]; var language: String }
            let out = (try? JSONDecoder().decode(Out.self, from: Data(json.utf8))) ?? Out(segments: [], language: "unknown")
            return (json, out.segments, out.language)
        }
    }

    /// `transcript.md` as the core writes it.
    static func markdown(title: String, date: String, transcriptJSON: String) -> String {
        run { text(mc_tx_markdown(title, date, transcriptJSON)) } ?? ""
    }

    struct SpeakerTurn: Decodable, Sendable { var speaker: Int; var start: Double; var end: Double }

    /// Speaker turns numbered by first appearance, from the speaker model's raw stretches.
    static func turns(raw: [(Int64, Int64, Int32)], speakers: Int) -> [SpeakerTurn] {
        let text = "[" + raw.map { "[\($0.0),\($0.1),\($0.2)]" }.joined(separator: ",") + "]"
        guard let out = run({ Core.text(mc_diarize_turns(text, Int32(speakers))) }) else { return [] }
        return (try? JSONDecoder().decode([SpeakerTurn].self, from: Data(out.utf8))) ?? []
    }

    /// Writes transcript.md and updates the manifest of a meeting folder; returns an error message, or nil.
    static func writeTranscript(folder: URL, json: String, date: String, model: String) -> String? {
        let error = run { text(mc_tx_write(folder.path, json, date, model)) } ?? "internal error"
        return error.isEmpty ? nil : error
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
    static func export(record: SessionRecord, sessionDirectory: URL, meetingsRoot: URL) async throws -> URL {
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
            // A picture that cannot be made costs the meeting its video, never its audio.
            if let webcam = plan.webcam {
                do { try await VideoTools.join(webcam) } catch { try? FileManager.default.removeItem(atPath: webcam.out) }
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

// MARK: - Library, transcript and trim (core/src/library.rs, transcript.rs, waveform.rs)

extension Core {
    private static let snake: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String?) -> T? {
        json.flatMap { try? snake.decode(type, from: Data($0.utf8)) }
    }

    private struct Outcome: Decodable { var ok: String?; var error: String? }

    private static func outcome(_ json: String?) -> Result<String, MeetingError> {
        guard let result = decode(Outcome.self, json) else { return .failure(MeetingError(message: String(localized: "Something went wrong."))) }
        if let error = result.error { return .failure(MeetingError(message: error)) }
        return .success(result.ok ?? "")
    }

    struct MeetingError: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// The offset every date in the library is read with, so a meeting's folder name and its day agree with the clock on this Mac.
    static func utcOffset(at date: Date = Date()) -> Int64 { Int64(TimeZone.current.secondsFromGMT(for: date)) }

    struct LibraryRow: Decodable, Identifiable, Hashable, Sendable {
        var path: String
        var folder: String
        var title: String
        var startedAt: Int
        var durationSecs: Int
        /// `YYYY-MM-DD` in local time.
        var day: String
        var imported: Bool
        var hasTranscript: Bool
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    }

    struct Chapter: Codable, Hashable, Sendable, Identifiable {
        var startMs: Int
        var title: String
        var id: Int { startMs }
    }

    struct MeetingManifest: Decodable, Sendable {
        var title: String
        var startedAt: Int
        var durationSecs: Int
        var format: Format
        var language: String
        var speakers: [String]
        var imported: String?
        var model: String?
        var chapters: [Chapter]
    }

    struct Layout: Decodable, Sendable {
        var play: [String]
        var mic: String?
        var computer: String?
        var mix: String?
        var video: String?
    }

    struct MeetingInfo: Decodable, Sendable {
        var dir: String
        var manifest: MeetingManifest
        var labels: [String]
        var layout: Layout
        var mics: [String]
        var url: URL { URL(fileURLWithPath: dir, isDirectory: true) }
    }

    struct Turn: Decodable, Identifiable, Equatable, Sendable {
        var startMs: Int
        var speaker: String
        var text: String
        /// The turn's position in the transcript, which the core's edits address it by.
        var id: Int = 0
        enum CodingKeys: String, CodingKey { case startMs, speaker, text }
    }

    static func library(root: URL) -> [LibraryRow] {
        decode([LibraryRow].self, run { text(mc_library_scan(root.path, utcOffset())) }) ?? []
    }

    /// A meeting folder or its `.meeting-recorder` file.
    static func openMeeting(_ url: URL) -> MeetingInfo? {
        decode(MeetingInfo.self, run { text(mc_meeting_open(url.path, utcOffset())) })
    }

    static func renameMeeting(_ dir: URL, to title: String) -> Result<URL, MeetingError> {
        outcome(run { text(mc_meeting_rename(dir.path, title, utcOffset())) }).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func setSpeaker(_ dir: URL, index: Int, name: String) -> Result<Void, MeetingError> {
        outcome(run { text(mc_meeting_set_speaker(dir.path, index, name, utcOffset())) }).map { _ in }
    }

    static func setLanguage(_ dir: URL, to language: String) -> Result<Void, MeetingError> {
        outcome(run { text(mc_meeting_set_language(dir.path, language, utcOffset())) }).map { _ in }
    }

    static func parseTranscript(_ markdown: String) -> [Turn] {
        struct Parsed: Decodable { var segments: [Turn] }
        let turns = decode(Parsed.self, run { text(mc_transcript_parse(markdown)) })?.segments ?? []
        return turns.enumerated().map { var t = $1; t.id = $0; return t }
    }

    enum TranscriptEdit {
        case text(index: Int, String)
        case giveToNext(index: Int, people: [String])
        case delete(index: Int)
        case title(String)

        fileprivate var json: String {
            let object: [String: Any] = switch self {
            case .text(let i, let t): ["op": "text", "index": i, "text": t]
            case .giveToNext(let i, let p): ["op": "next", "index": i, "people": p]
            case .delete(let i): ["op": "delete", "index": i]
            case .title(let t): ["op": "title", "title": t]
            }
            return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
    }

    static func edit(_ markdown: String, _ edit: TranscriptEdit) -> String? {
        run { text(mc_transcript_edit(markdown, edit.json)) }
    }

    static func findTurns(in markdown: String, query: String) -> [Int] {
        decode([Int].self, run { text(mc_transcript_find(markdown, query)) }) ?? []
    }

    static func stepMatch(_ matches: [Int], current: Int?, forward: Bool, fromLine: Int) -> Int? {
        let list = matches.map(Int64.init)
        let found = run { list.withUnsafeBufferPointer { mc_find_step($0.baseAddress, $0.count, Int64(current ?? -1), forward, Int64(fromLine)) } }
        return found < 0 ? nil : Int(found)
    }

    static func turnIndex(at positionMs: Int, starts: [Int]) -> Int? {
        let list = starts.map(Int64.init)
        let found = run { list.withUnsafeBufferPointer { mc_segment_at($0.baseAddress, $0.count, Int64(positionMs)) } }
        return found < 0 ? nil : Int(found)
    }

    static func plainTranscript(_ markdown: String) -> String { run { text(mc_transcript_plain(markdown)) } ?? "" }

    // MARK: Waveform

    /// Frames per kept peak: 50 ms at 48 kHz (`waveform::FRAMES_PER_PEAK`).
    static let framesPerPeak = 2_400

    static func blockPeaks(_ samples: UnsafeBufferPointer<Float>) -> [Float] {
        let capacity = samples.count / framesPerPeak + 1
        var out = [Float](repeating: 0, count: capacity)
        let n = out.withUnsafeMutableBufferPointer { mc_block_peaks(samples.baseAddress, samples.count, framesPerPeak, $0.baseAddress, capacity) }
        return Array(out.prefix(n))
    }

    static func peakColumns(_ peaks: [Float], from: Double, to: Double, columns: Int) -> [Float] {
        guard columns > 0 else { return [] }
        var out = [Float](repeating: 0, count: columns)
        peaks.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { mc_peak_columns(p.baseAddress, p.count, from, to, $0.baseAddress, columns) } }
        return out
    }

    // MARK: Trim

    struct TrimPlan: Decodable, Sendable {
        var staging: String
        var folder: String
        var files: [String]
        var startUs: Int
        var durationUs: Int
    }

    static func trimPrepare(_ dir: URL, startUs: Int, untilUs: Int, title: String) -> Result<TrimPlan, MeetingError> {
        struct Failure: Decodable { var error: String }
        let json = run { text(mc_trim_prepare(dir.path, Int64(startUs), Int64(untilUs), title, utcOffset())) }
        if let failure = decode(Failure.self, json) { return .failure(MeetingError(message: failure.error)) }
        guard let plan = decode(TrimPlan.self, json) else { return .failure(MeetingError(message: String(localized: "Something went wrong."))) }
        return .success(plan)
    }

    /// Gives a finished copy its name and returns its folder.
    static func finishTrim(_ plan: TrimPlan) -> URL? {
        run { text(mc_export_finish(plan.staging, plan.folder)) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}

// MARK: - Chapters, actions and imports (core/src/chapters.rs, actions.rs)

extension Core {
    /// The model chapters are made with: pinned by revision and SHA-256 in the core.
    struct ChaptersModel: Decodable, Equatable, Sendable {
        var name: String
        var file: String
        var url: String
        var sizeBytes: Int64
        var sha256: String
        var license: String
        var contextTokens: Int
        /// How much transcript one title request may hold.
        var budgetTokens: Int
    }

    static let chaptersModel: ChaptersModel = {
        guard let model = decode(ChaptersModel.self, run { text(mc_chapters_model()) }) else { fatalError("The core has no chapters model") }
        return model
    }()

    static func chaptersEligible(durationSecs: Int) -> Bool { mc_chapters_eligible(Int64(durationSecs)) }

    /// Runs the model on this Mac for one part of a transcript.
    protocol ChapterTitler: AnyObject {
        /// The model's answer to `prompt`, or nil when the model cannot run.
        func answer(_ prompt: String) -> String?
    }

    /// Blocking, for as long as the model takes: run it off the main thread.
    static func makeChapters(of meeting: URL, titler: any ChapterTitler) -> Result<Void, MeetingError> {
        let ask: MCTitleFn = { user, prompt, out, capacity in
            guard let user, let prompt, let out, capacity > 0 else { return -1 }
            let titler = Unmanaged<AnyObject>.fromOpaque(user).takeUnretainedValue() as! any ChapterTitler
            guard let answer = titler.answer(String(cString: prompt)) else { return -1 }
            let bytes = Array(answer.utf8.prefix(capacity - 1))
            bytes.withUnsafeBytes { if let base = $0.baseAddress { memcpy(out, base, $0.count) } }
            out[bytes.count] = 0
            return Int64(bytes.count)
        }
        // The core calls back only while mc_chapters_make runs; `titler` is kept alive across it.
        return withExtendedLifetime(titler) {
            let user = Unmanaged.passUnretained(titler as AnyObject).toOpaque()
            return outcome(run { text(mc_chapters_make(meeting.path, Int64(chaptersModel.budgetTokens), ask, user, utcOffset())) }).map { _ in }
        }
    }

    struct Action: Codable, Hashable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable { case shortcut, script }
        var id: String
        var name: String
        var kind: Kind
        /// A Shortcut's name, or a shell script.
        var target: String
        var auto: Bool
        var start: Bool
    }

    struct ActionOutcome: Decodable, Equatable, Sendable {
        var message: String
        var url: String?
    }

    static func loadActions(from file: URL) -> [Action] {
        (try? JSONDecoder().decode([Action].self, from: Data((run { text(mc_actions_load(file.path)) } ?? "[]").utf8))) ?? []
    }

    static func saveActions(_ actions: [Action], to file: URL) -> Result<Void, MeetingError> {
        guard let json = try? JSONEncoder().encode(actions) else { return .failure(MeetingError(message: String(localized: "Something went wrong."))) }
        return outcome(run { text(mc_actions_save(file.path, String(decoding: json, as: UTF8.self))) }).map { _ in }
    }

    private static func actionOutcome(_ json: String?) -> Result<ActionOutcome, MeetingError> {
        struct Failure: Decodable { var error: String }
        if let failure = decode(Failure.self, json) { return .failure(MeetingError(message: failure.error)) }
        guard let done = decode(ActionOutcome.self, json) else { return .failure(MeetingError(message: String(localized: "Something went wrong."))) }
        return .success(done)
    }

    private static func actionJSON(_ action: Action) -> String {
        (try? JSONEncoder().encode(action)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Blocking: run it off the main thread.
    static func runAction(_ action: Action, on meeting: URL) -> Result<ActionOutcome, MeetingError> {
        actionOutcome(run { text(mc_actions_run(actionJSON(action), meeting.path, utcOffset())) })
    }

    /// Blocking: run it off the main thread.
    static func runFromStart(_ action: Action) -> Result<ActionOutcome, MeetingError> {
        actionOutcome(run { text(mc_actions_run_start(actionJSON(action))) })
    }

    /// The names in the user's Shortcuts library. Blocking.
    static func shortcutNames() -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data((run { text(mc_actions_shortcuts()) } ?? "[]").utf8))) ?? []
    }

    static func fingerprint(of meeting: URL) -> String { run { text(mc_actions_fingerprint(meeting.path)) } ?? "" }

    struct ImportPlan: Decodable, Sendable {
        var staging: String
        var folder: String
    }

    static func importPrepare(root: URL, fileName: String, durationSecs: Int) -> Result<ImportPlan, MeetingError> {
        struct Failure: Decodable { var error: String }
        let json = run { text(mc_import_prepare(root.path, fileName, Int64(Date().timeIntervalSince1970), Int64(durationSecs), utcOffset())) }
        if let failure = decode(Failure.self, json) { return .failure(MeetingError(message: failure.error)) }
        guard let plan = decode(ImportPlan.self, json) else { return .failure(MeetingError(message: String(localized: "Something went wrong."))) }
        return .success(plan)
    }

    static func finishImport(_ plan: ImportPlan) -> URL? {
        run { text(mc_export_finish(plan.staging, plan.folder)) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}

// MARK: - Webcam and meeting notes (core/src/webcam.rs, notes.rs)

extension Core {
    struct Camera: Codable, Equatable, Sendable, Identifiable, Hashable {
        var id: String
        var name: String
        /// Made by software, such as a virtual camera app, not by hardware.
        var virtualCamera = false
        enum CodingKeys: String, CodingKey { case id, name, virtualCamera = "virtual_camera" }
    }

    /// The cameras in the order to offer them, and the one to record: the saved one when it is present, else the first real camera.
    static func chooseCamera(from cameras: [Camera], saved: String) -> (cameras: [Camera], pick: String?) {
        struct Answer: Decodable { var cameras: [Camera]; var pick: String? }
        guard let json = try? JSONEncoder().encode(cameras),
              let out = run({ text(mc_webcam_choose(String(decoding: json, as: UTF8.self), saved)) }),
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(out.utf8))
        else { return (cameras, nil) }
        return (answer.cameras, answer.pick)
    }

    /// Lists a finished camera part of a recording with where it sits on the audio's clock, in seconds.
    @discardableResult
    static func addWebcamPart(sessionDirectory: URL, file: String, start: Double, end: Double) -> Bool {
        run { mc_webcam_add_part(sessionDirectory.path, file, start, end) }
    }

    // MARK: Support

    /// The static Pix BR Code for a key, merchant name and city.
    static func pixPayload(key: String, name: String, city: String) -> String { run { text(mc_support_pix_payload(key, name, city)) } ?? "" }
    static func showsPix(region: String, key: String) -> Bool { run { mc_support_shows_pix(region, key) } }
    /// Whether the one Support reminder is due; the first call starts the fourteen days.
    static func supportReminderDue(dir: URL, now: Date, busy: Bool) -> Bool { run { mc_support_reminder_due(dir.path, Int64(now.timeIntervalSince1970), busy) } }
    static func supportReminderShown(dir: URL, now: Date) { run { mc_support_reminder_shown(dir.path, Int64(now.timeIntervalSince1970)) } }

    /// The old defaults domain's keys to copy into the new one, decided by the core.
    static func settingsToCopy(oldKeys: [String], newKeys: [String], alreadyDone: Bool) -> [String] {
        func json(_ keys: [String]) -> String { (try? JSONEncoder().encode(keys)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }
        let out = run { text(mc_identity_settings_to_copy(json(oldKeys), json(newKeys), alreadyDone)) } ?? "[]"
        return (try? JSONDecoder().decode([String].self, from: Data(out.utf8))) ?? []
    }

    /// The paragraphs of the notes, in UTF-16 units, and the one with the cursor.
    struct NotesState: Decodable, Sendable {
        var paragraphs: [[Int]]
        var lit: Int?
        func range(_ index: Int) -> NSRange? {
            guard paragraphs.indices.contains(index), paragraphs[index].count == 2 else { return nil }
            return NSRange(location: paragraphs[index][0], length: paragraphs[index][1] - paragraphs[index][0])
        }
    }

    static func notesLit(_ text: String, cursor: Int) -> NotesState {
        run { Self.text(mc_notes_lit(text, max(cursor, 0))) }.flatMap { try? JSONDecoder().decode(NotesState.self, from: Data($0.utf8)) } ?? NotesState(paragraphs: [], lit: nil)
    }

    /// Where the next or previous paragraph starts, in UTF-16 units; nil when the notes have none.
    static func notesJump(_ text: String, cursor: Int, forward: Bool) -> Int? {
        let at = run { mc_notes_jump(text, max(cursor, 0), forward) }
        return at < 0 ? nil : Int(at)
    }
}

// MARK: Updates

extension Core {
    /// What the signed update list offers: the fields of a release the core accepted.
    struct UpdateRelease: Decodable, Equatable, Sendable {
        var version: String
        var url: String
        var sha256: String
        var notes: String?
    }

    /// Why the core refused an update list, a download or an app, by its stable code.
    enum UpdateProblem: String, Sendable {
        case notConfigured = "not_configured", tooLarge = "too_large", unreadable, badSignature = "bad_signature"
        case invalidEntry = "invalid_entry", preRelease = "pre_release", wrongApp = "wrong_app", wrongVersion = "wrong_version"
        case hashMismatch = "hash_mismatch"
    }

    enum UpdateCheck: Equatable, Sendable {
        case upToDate
        case available(UpdateRelease)
        case refused(UpdateProblem)
    }

    /// How a copy of the app is signed, as the core names it.
    enum SigningKind: String, Sendable { case developerID = "developer_id", ownCertificate = "own_certificate", adHoc = "ad_hoc", unsigned }

    struct UpdateHelper: Decodable, Sendable {
        var script: String
        var confirmSeconds: Int
        enum CodingKeys: String, CodingKey { case script, confirmSeconds = "confirm_seconds" }
    }

    /// Whether a build holds an update address and a usable public key. A source build holds neither and never checks.
    static func updateConfigured(feed: String?, key: String?, allowLocal: Bool) -> Bool {
        run { mc_update_configured(feed ?? "", key ?? "", allowLocal) }
    }

    /// Checks the signed list's bytes against its signature and the embedded key, and against the running version.
    static func updateCheck(feed: Data, signature: String, key: String, current: String, allowLocal: Bool) -> UpdateCheck {
        struct Answer: Decodable { var status: String; var release: UpdateRelease?; var problem: String? }
        let out: String? = feed.withUnsafeBytes { raw in
            run { text(mc_update_check(raw.bindMemory(to: UInt8.self).baseAddress, feed.count, signature, key, current, allowLocal)) }
        }
        guard let out, let answer = try? JSONDecoder().decode(Answer.self, from: Data(out.utf8)) else { return .refused(.unreadable) }
        switch answer.status {
        case "up_to_date": return .upToDate
        case "available": return answer.release.map { .available($0) } ?? .refused(.unreadable)
        default: return .refused(answer.problem.flatMap(UpdateProblem.init) ?? .unreadable)
        }
    }

    private static func problem(_ out: String?) -> UpdateProblem? {
        // No answer from the core is a failed check, never a pass.
        guard let out else { return .unreadable }
        return out.isEmpty ? nil : (UpdateProblem(rawValue: out) ?? .unreadable)
    }

    static func updateDownloadProblem(_ dmg: URL, sha256: String) -> UpdateProblem? {
        problem(run { text(mc_update_download_problem(dmg.path, sha256)) })
    }

    static func updateAppProblem(foundBundleID: String, wantBundleID: String, foundVersion: String, releaseVersion: String, current: String) -> UpdateProblem? {
        problem(run { text(mc_update_app_problem(foundBundleID, wantBundleID, foundVersion, releaseVersion, current)) })
    }

    /// "recording" or "transcribing" while an update must wait; nil when it may go ahead.
    static func updateInstallBlocker(recording: Bool, transcribing: Bool) -> String? {
        let out = run { text(mc_update_install_blocker(recording, transcribing)) } ?? "recording"
        return out.isEmpty ? nil : out
    }

    static func signingKind(valid: Bool, adHoc: Bool, developerID: Bool) -> SigningKind {
        SigningKind(rawValue: run { text(mc_update_signing_kind(valid, adHoc, developerID)) } ?? "") ?? .unsigned
    }

    static func updateHelper() -> UpdateHelper? {
        run { text(mc_update_helper()) }.flatMap { try? JSONDecoder().decode(UpdateHelper.self, from: Data($0.utf8)) }
    }

    static func updateSignatureURL(_ feed: URL) -> URL? {
        run { text(mc_update_signature_url(feed.absoluteString)) }.flatMap(URL.init(string:))
    }
}
