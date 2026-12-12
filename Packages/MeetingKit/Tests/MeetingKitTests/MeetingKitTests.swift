import AVFoundation
import Foundation
import Testing
@testable import MeetingKit

// Intent sources: the original recorder's meeting.rs / audio.rs / export.rs behavior (v1.9.0)
// that the macOS port must keep, and the task's "tracks stay in step" requirement.

@Suite("Naming")
struct NamingTests {
    @Test func unsafeCharactersBecomeDashes() { #expect(Naming.safeName(" Q3: plan/review. ") == "Q3- plan-review") }
    @Test func emptyNameIsMeeting() { #expect(Naming.safeName(" .. ") == "Meeting") }
    @Test func folderNameUsesLocalMinute() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let date = cal.date(from: DateComponents(year: 2026, month: 9, day: 24, hour: 14, minute: 0))!
        #expect(Naming.folderName(startedAt: date, title: "Weekly sync", calendar: cal) == "202609241400 Weekly sync")
    }
}

@Suite("Manifest")
struct ManifestTests {
    // The exact JSON the original's to_json writes for a plain recording.
    static let original = """
    {
      "app": "meeting-recorder",
      "version": 1,
      "title": "Weekly",
      "started_at": 1790000000,
      "duration_secs": 61,
      "format": "stereo",
      "language": "pt",
      "speakers": [
        "You",
        "Remote"
      ],
      "labels": [],
      "imported": null,
      "speaker_count": null,
      "model": null,
      "chapters": [],
      "chapters_by": null
    }

    """

    @Test func writesTheOriginalsVersion1Fields() throws {
        let m = Manifest(title: "Weekly", startedAt: 1_790_000_000, durationSecs: 61, format: .stereo, language: "pt")
        #expect(String(decoding: try m.jsonData(), as: UTF8.self) == Self.original)
    }
    @Test func readsWhatItWrites() throws {
        let m = Manifest(title: "A/B", startedAt: 5, durationSecs: 9, format: .separate, language: "en",
                         speakers: ["Ana", "Bob"], labels: ["You", "Remote"], chapters: [Chapter(startMs: 1000, title: "Intro")], chaptersBy: "claude")
        #expect(Manifest(jsonData: try m.jsonData()) == m)
    }
    @Test func legacySpeakerObjectIsRead() {
        let json = #"{"title":"Old","started_at":1,"speakers":{"you":" Jan ","remote":""}}"#
        let m = Manifest(jsonData: Data(json.utf8))
        #expect(m?.speakers == ["Jan", "Remote"])
        #expect(m?.format == .mono)
        #expect(m?.language == "auto")
    }
    @Test func missingTitleIsRejected() { #expect(Manifest(jsonData: Data(#"{"started_at":1}"#.utf8)) == nil) }
    @Test func sameNamedSpeakersAreOnePerson() {
        #expect(Manifest(title: "x", startedAt: 0, speakers: ["Jankees", "Jankees", "Denise"]).people == ["Jankees", "Denise"])
    }
    @Test func folderWithoutManifestIsReadFromItsName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("202609241400 Weekly sync")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("mic.m4a").path, contents: Data())
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let opened = try #require(Manifest.open(dir, calendar: cal))
        #expect(opened.manifest.title == "Weekly sync")
        #expect(opened.manifest.format == .separate)
        #expect(opened.manifest.startedAt == 1790258400)
    }
    @Test func renamingReplacesTheOldManifestFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var m = Manifest(title: "One", startedAt: 1)
        try m.write(in: dir); m.title = "Two"; try m.write(in: dir)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["Two.meeting-recorder"])
    }
}

@Suite("Meter")
struct MeterTests {
    @Test func scaleRunsMinus60ToZeroDB() {
        #expect(Meter.level(peak: 0) == 0)
        #expect(Meter.level(peak: 1) == 1)
        #expect(abs(Meter.level(peak: 0.001)) < 1e-6)   // -60 dB
        #expect(abs(Meter.level(peak: 0.0316227766) - 0.5) < 1e-6) // -30 dB
    }
    @Test func historyKeepsItsLength() {
        var h = WaveHistory(capacity: 3); h.push(0.5); h.push(0.7)
        #expect(h.values == [0, 0.5, 0.7])
    }
}

@Suite("Gain sharing")
struct GainShareTests {
    static func tone(_ amp: Double, _ n: Int) -> [Int16] { (0..<n).map { Int16(amp * 32767 * sin(Double($0) * 0.1)) } }

    @Test func theSpeakingMicWinsOverTheIdleOne() {
        var s = GainSharer(inputs: 2)
        var out: [Int16] = []
        for _ in 0..<10 { out = s.mix([Self.tone(0.5, 960), Self.tone(0.001, 960)]) }
        let loud = Self.tone(0.5, 960)
        // Almost all of the speaking mic comes through: gain near 1, not 1/2.
        let got: Double = out.reduce(0) { $0 + abs(Double($1)) }
        let want: Double = loud.reduce(0) { $0 + abs(Double($1)) }
        let ratio = got / want
        #expect(ratio > 0.95)
    }
    @Test func aShorterTrackIsSilenceAfterItsEnd() {
        var s = GainSharer(inputs: 2)
        let out = s.mix([Self.tone(0.3, 960), Self.tone(0.3, 100)])
        #expect(out.count == 960)
    }
}

@Suite("Speech level")
struct SpeechLevelTests {
    @Test func quietSpeechIsBoostedToTarget() {
        // A tone with RMS 0.03 should gain 20*log10(0.125/0.03) = 12.4 dB.
        let n = PCM.rate * 2
        let amp = 0.03 * 2.0.squareRoot()
        let samples = (0..<n).map { Int16(amp * 32767 * sin(Double($0) * 0.05)) }
        #expect(abs(SpeechLevel.gainDB(of: samples) - 12.4) < 0.3)
    }
    @Test func hissIsLeftAlone() { #expect(SpeechLevel.gainDB(of: [Int16](repeating: 20, count: PCM.rate)) == 0) }
    @Test func boostIsCapped() {
        let samples = (0..<PCM.rate).map { Int16(0.004 * 32767 * sin(Double($0) * 0.05)) }
        #expect(SpeechLevel.gainDB(of: samples) == 24)
    }
    @Test func limiterStaysBelowFullScale() { #expect(SpeechLevel.limit(5) < 1 && SpeechLevel.limit(-5) > -1 && SpeechLevel.limit(0.5) == 0.5) }
}

@Suite("Timeline")
struct TimelineTests {
    static let chunk = PCM.chunkFrames
    func running(seconds: Int) -> Timeline {
        var t = Timeline(at: 0); t.wrote(seconds * PCM.rate)
        _ = t.silenceBefore(chunkFrames: 0, at: Double(seconds)) // the last chunk arrived just now
        return t
    }
    @Test func audioThatKeepsComingNeedsNothing() {
        var t = running(seconds: 10)
        #expect(t.silenceBefore(chunkFrames: Self.chunk, at: 10.02) == 0)
    }
    @Test func aStalledDeviceCatchesUpWithSilence() {
        var t = running(seconds: 10)
        // Nothing for 2 s, then a chunk: 2 s of silence minus the chunk itself.
        let missing = t.silenceBefore(chunkFrames: Self.chunk, at: 12.0)
        #expect(missing == 2 * PCM.rate - Self.chunk)
    }
    @Test func aDeviceThatIsGoneFollowsTheClock() {
        var t = running(seconds: 10)
        #expect(t.silenceWhenIdle(at: 10.1) == 0)
        let n = t.silenceWhenIdle(at: 11.0)
        #expect(n == PCM.rate)
        t.wrote(n)
        #expect(t.silenceWhenIdle(at: 11.5) == PCM.rate / 2)
    }
    @Test func pausedTimeDoesNotCount() {
        var t = running(seconds: 10)
        t.setPaused(true, at: 10); #expect(t.silenceWhenIdle(at: 15) == 0)
        t.setPaused(false, at: 15)
        #expect(t.silenceBefore(chunkFrames: Self.chunk, at: 15.02) == 0)
    }
    @Test func firstChunkOfALateDeviceStartsWithSilence() {
        var t = Timeline(at: 0)
        #expect(t.silenceBefore(chunkFrames: Self.chunk, at: 1.0, first: true) == PCM.rate - Self.chunk)
    }
}

@Suite("Microphone choice")
struct MicChoiceTests {
    let present = [Microphone(id: "a", name: "Built-in"), Microphone(id: "b", name: "USB")]
    @Test func chosenAndPresentWin() { #expect(MicrophoneChoice.pick(present: present, defaultID: "a", chosen: ["b", "gone"]) == ["b"]) }
    @Test func nothingChosenUsesTheDefault() { #expect(MicrophoneChoice.pick(present: present, defaultID: "b", chosen: nil) == ["b"]) }
    @Test func chosenButAllGoneFallsBack() { #expect(MicrophoneChoice.pick(present: present, defaultID: "zz", chosen: ["gone"]) == ["a"]) }
    @Test func explicitlyEmptyMeansNoMic() { #expect(MicrophoneChoice.pick(present: present, defaultID: "a", chosen: []).isEmpty) }
}

@Suite("Sessions and export")
struct SessionExportTests {
    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func record(_ store: SessionStore, format: Format, seconds: Int, mics: Int, pid: Int32 = 1) throws -> (SessionRecord, URL) {
        var tracks = (1...mics).map { TrackInfo(kind: .mic, file: "mic-\($0).raw", deviceName: "Mic \($0)") }
        tracks.append(TrackInfo(kind: .computer, file: "computer.raw", deviceName: "Mac"))
        let rec = SessionRecord(title: "Weekly: sync", startedAt: Date(timeIntervalSince1970: 1_790_000_000), format: format, language: "pt", tracks: tracks, pid: pid)
        let dir = try store.create(rec)
        for (i, t) in tracks.enumerated() {
            let w = try RawTrackWriter(url: dir.appendingPathComponent(t.file))
            // 440 Hz-ish speech-like tone; the computer track is shorter to prove padding.
            let n = (t.kind == .computer ? seconds - 1 : seconds) * PCM.rate
            try w.append((0..<n).map { Int16(3000 * sin(Double($0) * 0.057 * Double(i + 1))) })
            w.close()
        }
        return (rec, dir)
    }
    func duration(_ url: URL) throws -> (seconds: Double, channels: Int) {
        let f = try AVAudioFile(forReading: url)
        return (Double(f.length) / f.processingFormat.sampleRate, Int(f.processingFormat.channelCount))
    }

    @Test func crashedSessionIsOfferedAfterRestartButLiveOneIsNot() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let (dead, _) = try record(store, format: .mono, seconds: 2, mics: 1, pid: 111)
        _ = try record(store, format: .mono, seconds: 2, mics: 1, pid: 222)
        let orphans = store.orphans(isAlive: { $0 == 222 })
        #expect(orphans.map(\.id) == [dead.id])
        #expect(store.duration(of: dead) == 2)
    }
    @Test func rawWriterAppendsAcrossReopen() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("t.raw")
        var w = try RawTrackWriter(url: url); try w.append([1, 2, 3]); w.close()
        w = try RawTrackWriter(url: url); try w.appendSilence(frames: 2); w.close()
        let r = RawTrackReader(url: url); defer { r.close() }
        #expect(r.read(10) == [1, 2, 3, 0, 0])
    }
    @Test func monoMeetingFolderHasM4aManifestAndHiddenTracks() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root.appendingPathComponent("s"))
        let (rec, dir) = try record(store, format: .mono, seconds: 3, mics: 1)
        let out = try Exporter(meetingsRoot: root.appendingPathComponent("m")).export(rec, sessionDirectory: dir)
        #expect(out.lastPathComponent == Naming.folderName(startedAt: rec.startedAt, title: "Weekly: sync"))
        let (secs, ch) = try duration(out.appendingPathComponent("audio.m4a"))
        #expect(abs(secs - 3) < 0.1 && ch == 1)
        let m = try #require(Manifest.find(in: out))
        #expect(m.lastPathComponent == "Weekly- sync.meeting-recorder")
        let manifest = try #require(Manifest(jsonData: Data(contentsOf: m)))
        #expect(manifest.durationSecs == 3 && manifest.format == .mono && manifest.language == "pt")
        let hidden = try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent(".tracks").path).sorted()
        #expect(hidden == ["computer.flac", "mic-1.flac"])
        // The shorter computer track is padded, so both hidden copies are the same length.
        #expect(try duration(out.appendingPathComponent(".tracks/computer.flac")).seconds == (try duration(out.appendingPathComponent(".tracks/mic-1.flac"))).seconds)
    }
    @Test func stereoPutsMicLeftAndComputerRightInOneFile() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root.appendingPathComponent("s"))
        let (rec, dir) = try record(store, format: .stereo, seconds: 2, mics: 1)
        let out = try Exporter(meetingsRoot: root.appendingPathComponent("m")).export(rec, sessionDirectory: dir)
        #expect(try duration(out.appendingPathComponent("audio.m4a")).channels == 2)
    }
    @Test func separateWithTwoMicsKeepsEachMicAsFlac() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root.appendingPathComponent("s"))
        let (rec, dir) = try record(store, format: .separate, seconds: 2, mics: 2)
        let out = try Exporter(meetingsRoot: root.appendingPathComponent("m")).export(rec, sessionDirectory: dir)
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(names == [".tracks", "Weekly- sync.meeting-recorder", "computer.m4a", "mic-1.flac", "mic-2.flac", "mic.m4a"])
    }
    @Test func aRecordingWithNoAudioIsRefused() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root.appendingPathComponent("s"))
        let rec = SessionRecord(title: "x", startedAt: .now, format: .mono, language: "auto", tracks: [TrackInfo(kind: .mic, file: "mic-1.raw", deviceName: "m")], pid: 1)
        let dir = try store.create(rec)
        #expect(throws: ExportError.nothingRecorded) { try Exporter(meetingsRoot: root.appendingPathComponent("m")).export(rec, sessionDirectory: dir) }
    }
    @Test func twoMeetingsInTheSameMinuteDoNotCollide() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root.appendingPathComponent("s"))
        let (rec, dir) = try record(store, format: .mono, seconds: 1, mics: 1)
        let ex = Exporter(meetingsRoot: root.appendingPathComponent("m"))
        let a = try ex.export(rec, sessionDirectory: dir), b = try ex.export(rec, sessionDirectory: dir)
        #expect(a != b)
    }
}
