import AppKit
import SwiftUI

/// One notice, fourteen days after first use. The core decides when it is due; this shows it, clear of the compact panel.
@MainActor
final class SupportReminder {
    static let shared = SupportReminder()
    private var panel: NSPanel?
    private var timer: Timer?

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Meeting Recorder", isDirectory: true)
    }

    /// Looks shortly after launch, then every fifteen minutes: a Mac that stays on for weeks never relaunches the app.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in MainActor.assumeIsolated { SupportReminder.shared.check() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { SupportReminder.shared.check() }
    }

    private var busy: Bool {
        RecorderController.shared.phase != .idle || TranscriptionService.shared.isRunning || TranscriptionHub.shared.isTranscribing
    }

    func check() {
        guard panel == nil else { return }
        guard Core.supportReminderDue(dir: Self.dir, now: Date(), busy: busy) else { return }
        show()
        Core.supportReminderShown(dir: Self.dir, now: Date())
    }

    private func show() {
        let view = SupportNoticeView(support: { [weak self] in self?.close(); SupportRouter.shared.show() }, dismiss: { [weak self] in self?.close() })
        let host = NSHostingController(rootView: view)
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.titled, .closable, .nonactivatingPanel, .fullSizeContentView]
        p.title = String(localized: "Support Meeting Recorder")
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        // Shown once and never again, so it must be seen: above other windows, on every Space and beside a full-screen app.
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.setContentSize(host.view.fittingSize)
        if let screen = NSScreen.main {
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            p.setFrame(SupportPlacement.frame(size: p.frame.size, screen: screen.frame, menuBar: menuBar, avoid: CompactPanelController.shared.frame), display: false)
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct SupportNoticeView: View {
    let support: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "heart").font(.title2).foregroundStyle(.pink).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Enjoying Meeting Recorder?").font(.headline)
                    Text("It is free and open source. If it saves you time, you can support its development.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Not Now", action: dismiss)
                Button("Support…", action: support).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
