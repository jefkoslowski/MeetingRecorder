import AVFoundation
import Foundation

public enum ExportError: Error, Equatable { case nothingRecorded, cannotCreate(String) }

/// Turns the raw tracks of a session into the meeting folder: levelled audio as
/// .m4a (AAC), hidden `.tracks` mono FLAC copies, and the manifest.
public struct Exporter: Sendable {
    public var meetingsRoot: URL
    public var calendar: Calendar
    public init(meetingsRoot: URL, calendar: Calendar = .current) { self.meetingsRoot = meetingsRoot; self.calendar = calendar }

    public static let tracksFolder = ".tracks"

    /// Writes the meeting and returns its folder. The raw session is left in place;
    /// the caller removes it once this returns.
    public func export(_ record: SessionRecord, sessionDirectory: URL) throws -> URL {
        let files = record.tracks.map { (info: $0, url: sessionDirectory.appendingPathComponent($0.file)) }
        let length = files.map { RawTrackReader.frameCount(of: $0.url) }.max() ?? 0
        guard length > 0 else { throw ExportError.nothingRecorded }

        let folder = uniqueFolder(for: record)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { throw ExportError.cannotCreate(folder.path) }
        let work = sessionDirectory.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let mics = files.filter { $0.info.kind == .mic }
        let computer = files.first { $0.info.kind == .computer }
        // Several microphones become one track by gain sharing; each is kept on its own.
        let micMix: URL?
        if mics.count > 1 {
            micMix = work.appendingPathComponent("mic-mix.raw")
            try mixMics(mics.map(\.url), into: micMix!, length: length)
        } else { micMix = mics.first?.url }

        let micGain = micMix.map { gain(of: $0) } ?? 0
        let computerGain = computer.map { gain(of: $0.url) } ?? 0

        let tracks = folder.appendingPathComponent(Exporter.tracksFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
        for (n, mic) in mics.enumerated() {
            try encode([(mic.url, 0)], to: tracks.appendingPathComponent("mic-\(n + 1).flac"), flac: true, length: length, channels: 1)
        }
        if let computer { try encode([(computer.url, 0)], to: tracks.appendingPathComponent("computer.flac"), flac: true, length: length, channels: 1) }

        switch record.format {
        case .separate:
            if let micMix { try encode([(micMix, micGain)], to: folder.appendingPathComponent("mic.m4a"), flac: false, length: length, channels: 1) }
            if let computer { try encode([(computer.url, computerGain)], to: folder.appendingPathComponent("computer.m4a"), flac: false, length: length, channels: 1) }
            if mics.count > 1 {
                for (n, mic) in mics.enumerated() {
                    try encode([(mic.url, 0)], to: folder.appendingPathComponent("mic-\(n + 1).flac"), flac: true, length: length, channels: 1)
                }
            }
        case .stereo:
            try encode([(micMix, micGain), (computer?.url, computerGain)], to: folder.appendingPathComponent("audio.m4a"), flac: false, length: length, channels: 2)
        case .mono:
            try encode([(micMix, micGain), (computer?.url, computerGain)], to: folder.appendingPathComponent("audio.m4a"), flac: false, length: length, channels: 1, sum: true)
        }

        let manifest = Manifest(
            title: record.title, startedAt: Int(record.startedAt.timeIntervalSince1970),
            durationSecs: length / PCM.rate, format: record.format, language: record.language,
            labels: [])
        try manifest.write(in: folder)
        return folder
    }


    func uniqueFolder(for record: SessionRecord) -> URL {
        let base = Naming.folderName(startedAt: record.startedAt, title: record.title, calendar: calendar)
        var url = meetingsRoot.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = meetingsRoot.appendingPathComponent("\(base) \(n)", isDirectory: true); n += 1
        }
        return url
    }

    func gain(of url: URL) -> Double {
        let reader = RawTrackReader(url: url); defer { reader.close() }
        var analyzer = SpeechLevel.Analyzer()
        while case let block = reader.read(PCM.rate), !block.isEmpty { analyzer.add(block) }
        return analyzer.gainDB()
    }

    func mixMics(_ urls: [URL], into out: URL, length: Int) throws {
        let readers = urls.map { RawTrackReader(url: $0) }
        defer { readers.forEach { $0.close() } }
        let writer = try RawTrackWriter(url: out); defer { writer.close() }
        var sharer = GainSharer(inputs: urls.count)
        var left = length
        while left > 0 {
            let n = min(left, PCM.chunkFrames)
            try writer.append(sharer.mix(readers.map { $0.read(n) }))
            left -= n
        }
    }

    /// Encodes raw sources (each with its gain in dB) into one file, padded with
    /// silence to `length` so both sides end together.
    func encode(_ sources: [(URL?, Double)], to url: URL, flac: Bool, length: Int, channels: Int, sum: Bool = false) throws {
        let settings: [String: Any] = flac
            ? [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: Double(PCM.rate), AVNumberOfChannelsKey: channels]
            : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(PCM.rate), AVNumberOfChannelsKey: channels,
               AVEncoderBitRateKey: channels == 2 ? 96_000 : 64_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let readers = sources.map { source in (source.0.map { RawTrackReader(url: $0) }, source.1) }
        defer { readers.forEach { $0.0?.close() } }
        var left = length
        while left > 0 {
            let n = min(left, PCM.rate)
            let blocks: [[Float]] = readers.map { reader, gain in
                let raw = reader?.read(n) ?? []
                var floats = SpeechLevel.apply(gainDB: gain, to: raw)
                if floats.count < n { floats += [Float](repeating: 0, count: n - floats.count) }
                return floats
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)) else {
                throw ExportError.cannotCreate(url.path)
            }
            buffer.frameLength = AVAudioFrameCount(n)
            for c in 0..<channels {
                let dest = buffer.floatChannelData![c]
                for i in 0..<n {
                    dest[i] = sum ? SpeechLevel.limit(blocks.reduce(0) { $0 + $1[i] }) : blocks[min(c, blocks.count - 1)][i]
                }
            }
            try file.write(from: buffer)
            left -= n
        }
    }
}
