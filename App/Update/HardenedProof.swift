import AVFoundation
import Foundation

/// Features the hardened runtime could block, run for scripts/hardened-proof.sh in a build signed with the release entitlements.
/// Compiled only into that proof build (the HARDENED_PROOF flag); a release build has none of it.
///
///     hardened-proof mic | tap | camera | actions | chapters | download
///
/// Each prints one `proof <feature>: ok ...` line and exits 0, or prints why not and exits 1. Transcription needs no hook:
/// the proof build's own `transcribe-file` command is the real path.
@MainActor
enum HardenedProof {
    #if HARDENED_PROOF
    nonisolated static var requested: Bool {
        let args = CommandLine.arguments
        return args.count > 2 && args[1] == "hardened-proof"
    }

    nonisolated static func runMain() -> Never {
        let feature = CommandLine.arguments[2]
        Task.detached {
            let result = await run(feature)
            print(result.line); fflush(stdout)
            exit(result.ok ? 0 : 1)
        }
        dispatchMain()
    }

    private struct Outcome { var ok: Bool; var line: String }
    private static func ok(_ feature: String, _ detail: String) -> Outcome { Outcome(ok: true, line: "proof \(feature): ok \(detail)") }
    private static func fail(_ feature: String, _ detail: String) -> Outcome { Outcome(ok: false, line: "proof \(feature): FAILED \(detail)") }

    /// A permission prompt waits for a person; the proof reports a denial or a wait that runs out as a failure.
    /// `requestAccess` cannot be cancelled and a task group would wait for it, so a timer answers instead and the prompt's later answer is dropped.
    private static func access(_ type: AVMediaType) async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: type) == .authorized { return true }
        let once = OnceFlag()
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: type) { granted in if once.take() { continuation.resume(returning: granted) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if once.take() { continuation.resume(returning: false) } }
        }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
    }

    private static func run(_ feature: String) async -> Outcome {
        switch feature {
        case "mic":
            guard await access(.audio) else { return fail(feature, "microphone permission was not granted to this build") }
            let mics = AudioDevices.microphones()
            let defaultUID = AudioDevices.defaultInputUID()
            guard let mic = mics.first(where: { $0.id == defaultUID }) ?? mics.first else { return fail(feature, "no microphone") }
            let capture = MicCapture(microphone: mic)
            guard capture.start() else { return fail(feature, "the engine did not start") }
            try? await Task.sleep(for: .seconds(2))
            let peak = capture.sink.track.takePeak()
            capture.stop()
            return peak > 0 ? ok(feature, "samples arrived from \(mic.name), peak \(peak)") : fail(feature, "the engine ran but no sample arrived")
        case "tap":
            let tap = SystemAudioTap()
            guard tap.start() else { return fail(feature, tap.failure ?? "the tap did not start") }
            // Something to hear: the tap excludes this process, so the sound comes from another one. The first run asks for the
            // System Audio permission and delivers digital silence until it is allowed, so the sound is replayed until audio arrives.
            var peak: Float = 0
            let deadline = Date().addingTimeInterval(90)
            while peak == 0 && Date() < deadline {
                let player = Process()
                player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
                player.arguments = ["/System/Library/Sounds/Glass.aiff"]
                try? player.run()
                player.waitUntilExit()
                try? await Task.sleep(for: .milliseconds(500))
                peak = tap.sink.track.takePeak()
            }
            tap.stop()
            return peak > 0 ? ok(feature, "frames arrived, peak \(peak)") : fail(feature, "the tap ran for 90 s but no audio arrived (is System Audio allowed?)")
        case "camera":
            guard await access(.video) else { return fail(feature, "camera permission was not granted to this build") }
            guard let camera = WebcamCapture.cameras().first(where: { !$0.virtualCamera }) ?? WebcamCapture.cameras().first else { return fail(feature, "no camera") }
            let webcam = WebcamCapture()
            guard webcam.use(cameraID: camera.id) else { return fail(feature, "the camera could not be opened") }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("hardened-proof-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: file) }
            webcam.start()
            do { try webcam.beginPart(file: file) } catch { return fail(feature, "no part writer: \(error)") }
            let first = await webcam.firstFrame(limit: 10)
            let part = await webcam.endPart()
            webcam.stop()
            return first != nil && part != nil ? ok(feature, "\(camera.name) delivered a frame and \(String(format: "%.1f", part?.length ?? 0)) s of picture") : fail(feature, "no frame arrived from \(camera.name)")
        case "actions":
            let script = Core.Action(id: "proof-script", name: "Proof script", kind: .script, target: "echo hardened-proof-script-output", auto: false, start: true)
            let ran = Core.runFromStart(script)
            // shortcutNames() hides a launch failure as an empty list, so /usr/bin/shortcuts is run here and its exit is asserted.
            let list = Process()
            list.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            list.arguments = ["list"]
            list.standardOutput = Pipe()
            do { try list.run() } catch { return fail(feature, "/usr/bin/shortcuts could not be launched: \(error)") }
            list.waitUntilExit()
            guard list.terminationStatus == 0 else { return fail(feature, "/usr/bin/shortcuts list exited with \(list.terminationStatus)") }
            let names = Core.shortcutNames()
            // A Shortcut action goes through the same runner; a name that does not exist must come back as the shortcuts tool's own error.
            let missing = Core.runFromStart(Core.Action(id: "proof-shortcut", name: "Missing", kind: .shortcut, target: "Hardened proof shortcut that does not exist", auto: false, start: true))
            guard case .failure(let shortcutError) = missing else { return fail(feature, "a Shortcut that does not exist was reported as done") }
            guard case .success(let outcome) = ran else { return fail(feature, "the script action failed: \(ran)") }
            guard outcome.message.contains("hardened-proof-script-output") else { return fail(feature, "the script's output did not come back: \(outcome.message)") }
            let bad = Core.runFromStart(Core.Action(id: "proof-bad", name: "Failing", kind: .script, target: "echo broken >&2; exit 3", auto: false, start: true))
            guard case .failure = bad else { return fail(feature, "a failing script was reported as done") }
            return ok(feature, "script output returned, a failing script reported its error, /usr/bin/shortcuts listed \(names.count) shortcuts and a Shortcut action reported: \(shortcutError.localizedDescription)")
        case "chapters":
            // The real model: llama.cpp maps the model file and runs it on the GPU, which the hardened runtime could block.
            // The model is downloaded into the scratch home first, as a user's first run does.
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("hardened-proof-chapters-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let meeting = root.appendingPathComponent("202601011200 Weekly")
            try? FileManager.default.createDirectory(at: meeting, withIntermediateDirectories: true)
            let manifest = "{\"title\":\"Weekly\",\"started_at\":1767268800,\"duration_secs\":600}"
            var transcript = "# Weekly\n\n- **Duration:** 10:00\n\n## Transcript\n\n"
            let lines = ["Good afternoon. My colleagues and I remain squarely focused on achieving our dual mandate.",
                         "We decided to reduce our policy rate by one-half percentage point, to a range of 4.75 to 5 percent.",
                         "The labor market has cooled from its formerly overheated state, and inflation has eased substantially."]
            for i in 0..<20 { transcript += "**[\(Core.formatElapsed(i * 30))] \(i % 2 == 0 ? "Chair" : "Guest"):** \(lines[i % lines.count])\n\n" }
            do {
                try manifest.write(to: meeting.appendingPathComponent("Weekly.meeting-recorder"), atomically: true, encoding: .utf8)
                try transcript.write(to: meeting.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
                try await ModelStore.download(Core.chaptersModel, progress: { _ in })
            } catch { return fail(feature, "could not set up: \(error)") }
            let file = ModelStore.path(of: Core.chaptersModel)
            let made: Result<Void, Core.MeetingError>
            do {
                let titler = try LlamaTitler(file: file, contextTokens: Core.chaptersModel.contextTokens)
                defer { titler.close() }
                made = Core.makeChapters(of: meeting, titler: titler)
            } catch { return fail(feature, "the model did not load: \(error.localizedDescription)") }
            guard case .success = made else { return fail(feature, "chapters were not made: \(made)") }
            let saved = (try? String(contentsOf: meeting.appendingPathComponent("transcript.md"), encoding: .utf8)) ?? ""
            return saved.contains("## Chapters\n\n- [00:00] ") ? ok(feature, "the \(Core.chaptersModel.name) model ran on this Mac and the chapter list is in transcript.md") : fail(feature, "the chapter list is not in transcript.md")
        case "download":
            guard let model = Core.whisperModels.min(by: { $0.sizeMB < $1.sizeMB }) else { return fail(feature, "no model is listed") }
            do { try await ModelStore.download(model, progress: { _ in }) } catch { return fail(feature, "\(model.name): \(error.localizedDescription)") }
            let path = ModelStore.path(of: model)
            let hash = try? ModelStore.sha256(of: path)
            return hash == model.sha256 ? ok(feature, "\(model.name) (\(model.sizeMB) MB) arrived with the expected SHA-256 at \(path.path)") : fail(feature, "the file's hash differs")
        default:
            return fail(feature, "unknown feature")
        }
    }
    #else
    nonisolated static var requested: Bool { false }
    nonisolated static func runMain() -> Never { fatalError("not a proof build") }
    #endif
}
