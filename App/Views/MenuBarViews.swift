import AppKit
import SwiftUI

/// The menu bar item's label: a red dot and the time while recording.
struct MenuBarLabel: View {
    let controller: RecorderController
    var body: some View {
        if controller.isRecording {
            HStack(spacing: 4) {
                Image(nsImage: Self.redDot)
                Text(controller.clock).monospacedDigit()
            }
        } else {
            Image(systemName: "waveform.circle")
        }
    }
    /// Menu bar images are templated and lose color; a non-template image keeps the red.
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
            Divider()
            Button("Show Window") { NSApp.activate(); openWindow(id: "main") }
            Button(controller.compactVisible ? "Hide Compact Panel" : "Show Compact Panel") { controller.compactVisible.toggle() }
            Divider()
            Button("Quit Meeting Recorder") { NSApp.terminate(nil) }
        }
        .padding(14)
        .frame(width: 260)
    }
}
