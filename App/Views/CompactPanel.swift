import AppKit
import SwiftUI

/// A small always-on-top panel with the clock, waves and the main controls.
@MainActor
final class CompactPanelController {
    static let shared = CompactPanelController()
    private var panel: NSPanel?

    func setVisible(_ visible: Bool, controller: RecorderController) {
        if visible {
            if panel == nil {
                let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 76),
                                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
                                backing: .buffered, defer: false)
                p.title = String(localized: "Meeting Recorder")
                p.titleVisibility = .hidden
                p.titlebarAppearsTransparent = true
                p.isFloatingPanel = true
                p.level = .floating
                p.hidesOnDeactivate = false
                p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.contentView = NSHostingView(rootView: CompactView(controller: controller))
                p.setFrameAutosaveName("CompactPanel")
                if !p.setFrameUsingName("CompactPanel") { p.center() }
                NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { _ in
                    MainActor.assumeIsolated { controller.compactVisible = false }
                }
                panel = p
            }
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }
}

struct CompactView: View {
    @Bindable var controller: RecorderController

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                if controller.isRecording {
                    Image(nsImage: MenuBarLabel.redDot).accessibilityHidden(true)
                    Text(controller.clock).font(.title3.monospacedDigit())
                    VStack(spacing: 3) {
                        ForEach(controller.inputNames, id: \.id) { input in
                            if let wave = controller.waves[input.id] {
                                WaveView(history: wave, tint: input.id == "computer" ? .green : .accentColor, frozen: controller.phase == .paused).frame(height: 10)
                            }
                        }
                    }
                    Button { controller.togglePause() } label: { Image(systemName: controller.phase == .paused ? "play.fill" : "pause.fill") }
                        .accessibilityLabel(controller.phase == .paused ? Text("Resume") : Text("Pause"))
                    Button { controller.stop() } label: { Image(systemName: "stop.fill") }
                        .tint(.red).accessibilityLabel(Text("Stop"))
                } else {
                    Text("Not recording").foregroundStyle(.secondary)
                    Spacer()
                    Button { controller.start() } label: { Label("Start", systemImage: "record.circle") }.tint(.red)
                }
                Button { controller.showMainWindow() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel(Text("Show Window"))
            }
            .buttonStyle(.glass)
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 340, height: 76)
    }
}
