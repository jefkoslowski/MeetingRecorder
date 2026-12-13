import AppKit
import SwiftUI

/// The menu bar item's label: a red dot, the two mini waves and the time while recording.
struct MenuBarLabel: View {
    let controller: RecorderController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if controller.isRecording {
                HStack(spacing: 4) {
                    Image(nsImage: Self.recordingImage(mic: Self.micLevels(controller), computer: controller.waves["computer"] ?? [], paused: controller.phase == .paused))
                    Text(controller.clock).monospacedDigit()
                }
            } else {
                Image(systemName: "waveform.circle")
            }
        }
        .task { controller.openMainWindow = { if !LibraryWindows.shared.bringForward() { openWindow(id: "main") } } }
    }

    private static let bars = 10

    /// The loudest microphone at each step, so several microphones draw as one wave.
    private static func micLevels(_ controller: RecorderController) -> [Double] {
        let rings = controller.inputNames.filter { $0.id != "computer" }.compactMap { controller.waves[$0.id] }
        guard let count = rings.map(\.count).max() else { return [] }
        return (0..<count).map { i in rings.compactMap { $0.indices.contains(i) ? $0[i] : nil }.max() ?? 0 }
    }

    /// Menu bar images are templated and lose color; a non-template image keeps the red and the wave colors.
    static func recordingImage(mic: [Double], computer: [Double], paused: Bool) -> NSImage {
        let size = NSSize(width: 12 + CGFloat(bars) * 3, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            (paused ? NSColor.secondaryLabelColor : NSColor.systemRed).setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 3, width: 10, height: 10)).fill()
            for (row, (levels, color)) in [(mic, NSColor.controlAccentColor), (computer, NSColor.systemGreen)].enumerated() {
                color.setFill()
                let base = row == 0 ? 9.0 : 1.0
                for (i, level) in levels.suffix(bars).enumerated() {
                    let h = max(1, 6 * min(1, max(0, paused ? 0 : level)))
                    NSBezierPath(rect: NSRect(x: 12 + CGFloat(i + bars - min(bars, levels.count)) * 3, y: base, width: 2, height: h)).fill()
                }
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = String(localized: "Recording")
        return image
    }

    static let redDot: NSImage = {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            NSColor.systemRed.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill(); return true
        }
        image.isTemplate = false
        image.accessibilityDescription = String(localized: "Recording")
        return image
    }()
}

struct MenuBarContent: View {
    @Bindable var controller: RecorderController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if controller.isRecording {
                HStack {
                    Image(nsImage: MenuBarLabel.redDot)
                    Text(controller.clock).font(.title2.monospacedDigit())
                    if controller.phase == .paused { Text("Paused").foregroundStyle(.secondary) }
                }
                ForEach(controller.inputNames, id: \.id) { input in
                    if let wave = controller.waves[input.id] {
                        WaveView(history: wave, tint: input.id == "computer" ? .green : .accentColor, frozen: controller.phase == .paused)
                            .frame(height: 16)
                    }
                }
                HStack {
                    Button(controller.phase == .paused ? "Resume" : "Pause") { controller.togglePause() }
                    Button("Stop") { controller.stop() }.tint(.red)
                }
            } else {
                Text("Not recording").foregroundStyle(.secondary)
                Button("Start") { controller.start() }
            }
            if let message = controller.errorMessage {
                Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Button("OK") { controller.errorMessage = nil }
            }
            Divider()
            Button("Show Window") { NSApp.activate(); if !LibraryWindows.shared.bringForward() { openWindow(id: "main") } }
            Button(controller.compactVisible ? "Hide Compact Panel" : "Show Compact Panel") { controller.compactVisible.toggle() }
            Divider()
            Button("Quit Meeting Recorder") { NSApp.terminate(nil) }
        }
        .padding(14)
        .frame(width: 260)
    }
}
