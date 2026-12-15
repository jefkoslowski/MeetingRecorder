import AppKit
import SwiftUI

/// A small always-on-top panel: a borderless glass capsule with the clock, the meters and the main controls. It has no
/// title bar; dragging anywhere on it moves it, and its context menu hides it.
@MainActor
final class CompactPanelController {
    static let shared = CompactPanelController()
    private var panel: NSPanel?

    static let size = NSSize(width: 360, height: 60)

    /// Where the panel is while it is showing, so a notice can keep clear of it.
    var frame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }

    func setVisible(_ visible: Bool, controller: RecorderController) {
        if visible {
            if panel == nil {
                let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
                p.title = String(localized: "Meeting Recorder")
                p.isFloatingPanel = true
                p.level = .floating
                p.hidesOnDeactivate = false
                p.isReleasedWhenClosed = false
                p.isMovableByWindowBackground = true
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = true
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.contentView = NSHostingView(rootView: CompactView(controller: controller))
                p.setContentSize(Self.size)
                p.setFrameAutosaveName("CompactPanel")
                if !p.setFrameUsingName("CompactPanel") { p.center() }
                // The saved frame also holds a size; the capsule's size is fixed, so only the position is kept.
                p.setContentSize(Self.size)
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
    private var paused: Bool { controller.phase == .paused }

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                if controller.isRecording {
                    Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(paused ? Color.secondary : Color.red).accessibilityHidden(true)
                    Text(controller.clock).font(.title3.monospacedDigit())
                        .accessibilityLabel(paused ? Text("Paused \(controller.clock)") : Text("Recording \(controller.clock)"))
                    VStack(spacing: 3) {
                        ForEach(controller.inputNames, id: \.id) { input in
                            if let wave = controller.waves[input.id] {
                                WaveView(history: wave, tint: input.id == "computer" ? .orange : .accentColor, frozen: paused).frame(height: 10)
                            }
                        }
                    }
                    .frame(width: 70)
                    Button { controller.togglePause() } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                        .accessibilityLabel(paused ? Text("Resume") : Text("Pause"))
                    Button { controller.stop() } label: { Image(systemName: "stop.fill").foregroundStyle(.red) }
                        .accessibilityLabel(Text("Stop"))
                } else {
                    Text(LocalizedStringKey(controller.phase == .saving ? "Saving…" : "Not recording")).foregroundStyle(.secondary)
                    Button { controller.start() } label: { Label { Text("Record") } icon: { Image(systemName: "record.circle.fill").foregroundStyle(.red) } }
                        .disabled(controller.phase != .idle)
                }
                Button { controller.showMainWindow() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel(Text("Show Window"))
            }
            .buttonStyle(.glass)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular, in: .capsule)
        }
        // The panel never becomes key, which would draw its buttons as disabled.
        .environment(\.controlActiveState, .key)
        .contextMenu {
            Button("Hide Compact Panel") { controller.compactVisible = false }
        }
        .frame(width: CompactPanelController.size.width, height: CompactPanelController.size.height)
    }
}
