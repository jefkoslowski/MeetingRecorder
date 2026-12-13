import AudioEncoder
import AVFoundation
import Foundation

/// Saves a selected part of a meeting as a new meeting, as the original's trim.rs does. The core plans
/// the copy and writes its transcript, chapters, notes and manifest; this cuts the audio and video with
/// Apple's encoders. The original meeting is only read.
enum MeetingTrimmer {
    static func save(meeting: URL, from start: Double, to end: Double, title: String) async -> Result<URL, Core.MeetingError> {
        let startUs = Int((start * 1_000_000).rounded()), untilUs = Int((end * 1_000_000).rounded())
        let planned = await Task.detached { Core.trimPrepare(meeting, startUs: startUs, untilUs: untilUs, title: title) }.value
        let plan: Core.TrimPlan
        switch planned {
        case .success(let p): plan = p
        case .failure(let e): return .failure(e)
        }
        let staging = URL(fileURLWithPath: plan.staging, isDirectory: true)
        do {
            for file in plan.files {
                let source = meeting.appendingPathComponent(file), target = staging.appendingPathComponent(file)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let from = Double(plan.startUs) / 1_000_000, length = Double(plan.durationUs) / 1_000_000
                if file.hasSuffix(".mp4") {
                    try await VideoTools.cut(source, to: target, from: from, length: length)
                } else {
                    try await Task.detached { _ = try AudioEncoder.cut(input: source, output: target, start: from, duration: length) }.value
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            return .failure(Core.MeetingError(message: String(localized: "The copy could not be saved: \(error.localizedDescription)")))
        }
        guard let done = Core.finishTrim(plan) else {
            try? FileManager.default.removeItem(at: staging)
            return .failure(Core.MeetingError(message: String(localized: "The copy could not be saved.")))
        }
        return .success(done)
    }
}
