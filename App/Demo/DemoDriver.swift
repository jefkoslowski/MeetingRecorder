#if DEMO_MODE
import AppKit
import SwiftUI

/// Plays the demo script on the real app and writes a picture of the stage at about 12 frames a second to `frames/`, with
/// `frames.json` listing each one's scene and real time. Only this app's own window is asked of the window server, so the
/// person's other windows cannot appear. `scripts/demo/assemble.py` picks and times the frames.
@MainActor
final class DemoDriver {
    static let shared = DemoDriver()

    private let controller = RecorderController.shared
    private var stage = DemoStageState()
    private var frames: [[String: Any]] = []
    private var number = 0
    private var began = Date()
    private var window: NSWindow?
    private let writer = DispatchQueue(label: "demo.frames", qos: .utility)
    private var pointer: CGPoint?
    private var focusLostAt: Date?

    func start() {
        began = Date()
        try? FileManager.default.removeItem(at: DemoMode.framesRoot)
        try? FileManager.default.createDirectory(at: DemoMode.framesRoot, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .aqua)
        Task { @MainActor in
            let result: String
            do { try await run(); result = "ok" } catch { result = "failed: \(error)" }
            try? finish()
            try? result.write(to: DemoMode.framesRoot.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            exit(result == "ok" ? 0 : 1)
        }
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    // MARK: Script

    private func run() async throws {
        controller.openMainWindow?()
        try await wait("the window", 20) { LibraryWindows.shared.open.first != nil }
        let window = LibraryWindows.shared.open[0]
        self.window = window
        // A window server capture applies the window's alpha, so the window stays opaque and on screen for the run.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1))
        window.setFrame(NSRect(x: 40, y: 80, width: 860, height: 560), display: true)
        controller.startMonitoring()
        try await shoot("idle", seconds: 2.5)

        // Start Recording from the menu bar: the pointer goes to the item, the menu opens, the pointer goes to the row, the click.
        try await point(to: DemoStage.itemCenter, scene: "idle")
        stage.menuOpen = true
        stage.menuHighlight = nil
        try await shoot("menu-start", seconds: 0.5)
        let startRow = DemoStage.center(ofRow: "Start Recording", phase: .idle, clock: "0:00")
        try await point(to: startRow, scene: "menu-start", highlighting: 0)
        try await shoot("menu-start", seconds: 0.4)
        stage.menuOpen = false; stage.menuHighlight = nil; pointer = nil; stage.cursor = nil
        controller.start(named: "Release call")
        try await wait("recording", 5) { self.controller.phase == .recording }

        // The call plays in real time; the assembler uses a few seconds of it, then the end.
        while controller.elapsed < DemoFeed.seconds - 3 { try await shoot("recording", seconds: 0.25) }
        try await point(to: DemoStage.itemCenter, scene: "recording")
        stage.menuOpen = true
        try await shoot("menu-stop", seconds: 0.4)
        let stopRow = DemoStage.center(ofRow: "Stop Recording", phase: .recording, clock: controller.clock)
        try await point(to: stopRow, scene: "menu-stop", highlighting: 2)
        try await shoot("menu-stop", seconds: 0.4)
        while controller.elapsed < DemoFeed.seconds { try await shoot("menu-stop", seconds: 0.1) }
        stage.menuOpen = false; stage.menuHighlight = nil; stage.cursor = nil; pointer = nil
        controller.stop()

        // The real transcription runs; the assembler cuts the wait.
        let transcription = TranscriptionService.shared
        try await wait("the save", 120) { self.controller.phase == .idle && (self.controller.lastSaved != nil || self.controller.errorMessage != nil) }
        if let message = controller.errorMessage { throw Failure(description: "the save failed: \(message)") }
        guard let folder = controller.lastSaved else { throw Failure(description: "no saved meeting") }
        let transcript = folder.appendingPathComponent("transcript.md")
        let deadline = Date().addingTimeInterval(600)
        while !FileManager.default.fileExists(atPath: transcript.path) || transcription.isRunning {
            if case .failed(let why) = transcription.state { throw Failure(description: "the transcription failed: \(why)") }
            if Date() > deadline { throw Failure(description: "the transcription did not finish") }
            try await shoot("transcribing", seconds: 0.5)
        }
        try writeChapters(in: folder, transcript: transcript)
        // The chapters must be on screen before the first "transcript" frame and before the click, whose point assumes them.
        let generation = LibraryModel.shared.generation
        LibraryModel.shared.reload()
        try await wait("the library", 20) { LibraryModel.shared.generation > generation }
        try await Task.sleep(for: .milliseconds(500))
        try await shoot("transcript", seconds: 2.5)

        // A real mouse click on a line plays from it. The player is muted in this build.
        guard let target = lineTarget() else { throw Failure(description: "the window is gone") }
        try await point(to: target, scene: "transcript")
        try await shoot("transcript", seconds: 0.4)
        click()
        // The pointer and the focused row's action buttons would cover the line being played.
        stage.cursor = nil; pointer = nil
        window.makeFirstResponder(nil)
        try await shoot("playing", seconds: 9)
    }

    // MARK: Chapters

    /// The call is under three minutes, so the real chapter step offers nothing and no agent runs. The demo writes the three
    /// chapter titles itself, on lines of the real transcript, into the manifest the library reads.
    private func writeChapters(in folder: URL, transcript: URL) throws {
        let text = try String(contentsOf: transcript, encoding: .utf8)
        var starts: [Int] = []
        for line in text.split(separator: "\n") where line.hasPrefix("**[") {
            let clock = line.dropFirst(3).prefix(while: { $0 != "]" }).split(separator: ":").compactMap { Int($0) }
            if clock.count == 2 { starts.append((clock[0] * 60 + clock[1]) * 1000) }
        }
        // Each chapter opens on the first turn that starts at or after its topic's time in the call, never on the same turn twice,
        // so the split Whisper makes in a given run cannot put a heading over the wrong speech.
        let topics: [(title: String, from: Int)] = [("Kickoff", 0), ("Beta status", 5_000), ("Blurry previews", 25_000)]
        var chapters: [[String: Any]] = []
        var next = 0
        for topic in topics {
            guard let index = starts.indices.first(where: { $0 >= next && starts[$0] >= topic.from }) else {
                throw Failure(description: "no transcript turn starts at or after \(topic.from / 1000) s for the chapter \(topic.title)")
            }
            chapters.append(["start_ms": starts[index], "title": topic.title])
            next = index + 1
        }
        guard let manifest = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "meeting-recorder" }),
              var object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any]
        else { throw Failure(description: "no manifest to write chapters into") }
        object["chapters"] = chapters
        object["chapters_by"] = "demo"
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: manifest)
    }

    // MARK: Pointer and clicks

    private func point(to target: CGPoint, scene: String, highlighting row: Int? = nil) async throws {
        let from = pointer ?? CGPoint(x: DemoStage.size.width - 90, y: 160)
        let steps = 8
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let ease = t * t * (3 - 2 * t)
            pointer = CGPoint(x: from.x + (target.x - from.x) * ease, y: from.y + (target.y - from.y) * ease)
            stage.cursor = pointer
            if step == steps { stage.menuHighlight = row }
            try await shoot(scene, seconds: 0.06)
        }
    }

    /// The speaker label of the transcript's second line, as a distance from the window's top left (the text beside it is selectable
    /// and would take the click). SwiftUI builds no accessibility tree for an app nobody assists, so the row cannot be asked for its
    /// place; the layout is fixed by the window size set above, and the picture shows where the pointer really went.
    private static let lineInWindow = CGPoint(x: 368, y: 354)

    private func lineTarget() -> CGPoint? {
        guard let content = window?.contentView?.superview else { return nil }
        let inWindow = CGPoint(x: Self.lineInWindow.x, y: content.bounds.height - Self.lineInWindow.y)
        clickPoint = inWindow
        return stagePoint(forWindowPoint: inWindow, in: content)
    }

    private var clickPoint: CGPoint?

    private func stagePoint(forWindowPoint p: CGPoint, in content: NSView) -> CGPoint {
        let (scale, origin) = DemoStage.fit(content.bounds.size)
        // Window coordinates have their origin at the bottom left; the stage's is at the top left.
        return CGPoint(x: origin.x + p.x * scale, y: origin.y + (content.bounds.height - p.y) * scale)
    }

    private func click() {
        guard let window, let point = clickPoint else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
    }

    // MARK: Frames

    /// Draws frames for `seconds` of real time, at most 12 a second.
    private func shoot(_ scene: String, seconds: Double) async throws {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let frameStart = Date()
            // A window of an inactive app draws dimmed, and something else can take the focus mid-run: ask for it back and skip the frame.
            if NSApp.isActive, window?.isKeyWindow == true { try capture(scene); focusLostAt = nil } else {
                // A run that cannot get the focus back would otherwise end "ok" with a cut missing whole scenes.
                let lostAt = focusLostAt ?? Date()
                focusLostAt = lostAt
                if Date().timeIntervalSince(lostAt) > 5 { throw Failure(description: "the app lost the focus and could not take it back (active \(NSApp.isActive), key \(window?.isKeyWindow ?? false), scene \(scene), key window \(NSApp.keyWindow?.title ?? "none"), windows \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.title) \($0.frame) key=\($0.isKeyWindow) level=\($0.level.rawValue)" }), policy \(NSApp.activationPolicy().rawValue), modal \(NSApp.modalWindow != nil))") }
                NSApp.activate()
                window?.makeKeyAndOrderFront(nil)
            }
            let spent = Date().timeIntervalSince(frameStart)
            try await Task.sleep(for: .seconds(max(0, 1.0 / 12 - spent)))
        } while Date() < end
    }

    private func capture(_ scene: String) throws {
        stage.phase = controller.phase
        stage.clock = controller.clock
        stage.mic = controller.inputNames.filter { $0.id != "computer" }.compactMap { controller.waves[$0.id] }.first ?? []
        stage.computer = controller.waves["computer"] ?? []
        guard let window, let image = Self.windowImage(window) else { throw Failure(description: "the window server returned no picture of the window") }
        let renderer = ImageRenderer(content: DemoStage(window: image, state: stage))
        renderer.scale = 1
        guard let cg = renderer.cgImage else { throw Failure(description: "the stage could not be drawn") }
        number += 1
        let name = String(format: "%05d.png", number)
        frames.append(["file": name, "scene": scene, "t": Date().timeIntervalSince(began)])
        let url = DemoMode.framesRoot.appendingPathComponent(name)
        writer.async {
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    /// The window's own pixels as the window server composited them, glass and all. Only this window is asked for, so nothing else on
    /// the screen is read. `CGWindowListCreateImage` is hidden from Swift in this SDK but still in the system library.
    private typealias WindowCapture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowCapture: WindowCapture? = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: WindowCapture.self) }

    private static func windowImage(_ window: NSWindow) -> NSImage? {
        guard let capture = windowCapture else { return nil }
        let optionIncludingWindow: UInt32 = 1 << 3
        let ignoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        guard let cg = capture(.null, optionIncludingWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?.takeRetainedValue() else { return nil }
        let scale = window.backingScaleFactor
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
    }

    private func finish() throws {
        writer.sync {}
        let data = try JSONSerialization.data(withJSONObject: frames, options: [.prettyPrinted])
        try data.write(to: DemoMode.framesRoot.appendingPathComponent("frames.json"))
    }

    private func wait(_ what: String, _ seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { throw Failure(description: "timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
#endif
