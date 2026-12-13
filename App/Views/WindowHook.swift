import AppKit
import SwiftUI

/// Registers the window as a library window and asks before closing the last one while a recording or a
/// transcription is running, with the original's choices.
struct WindowHook: NSViewRepresentable {
    let controller: RecorderController

    func makeNSView(context: Context) -> HookView {
        let view = HookView()
        view.controller = controller
        return view
    }

    func updateNSView(_ view: HookView, context: Context) { view.controller = controller }

    final class HookView: NSView {
        var controller: RecorderController?
        private var proxy: CloseProxy?

        override func viewDidMoveToWindow() {
            guard let window, proxy == nil else { return }
            LibraryWindows.shared.register(window)
            let proxy = CloseProxy(original: window.delegate) { [weak self] window in self?.shouldClose(window) ?? true }
            window.delegate = proxy
            self.proxy = proxy
            // NSWindow.delegate is weak: the proxy lives as long as the window through this association.
            objc_setAssociatedObject(window, Unmanaged.passUnretained(self).toOpaque(), proxy, .OBJC_ASSOCIATION_RETAIN)
        }

        private func shouldClose(_ window: NSWindow) -> Bool {
            let others = LibraryWindows.shared.open.filter { $0 !== window }
            guard others.isEmpty, let controller else { return true }
            let hub = TranscriptionHub.shared
            if controller.isRecording {
                let alert = NSAlert()
                alert.messageText = String(localized: "Still recording")
                alert.informativeText = String(localized: "Closing stops the meeting. The audio is saved, then the window closes.")
                alert.addButton(withTitle: String(localized: "Keep recording"))
                alert.addButton(withTitle: String(localized: "Stop and close")).hasDestructiveAction = true
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertSecondButtonReturn else { return }
                    Task { @MainActor in
                        controller.onSaveFinished = { window.close() }
                        do { try controller.stopRecording() } catch { controller.onSaveFinished = nil; window.close() }
                    }
                }
                return false
            }
            let service = TranscriptionService.shared
            if hub.isTranscribing || service.isRunning {
                let alert = NSAlert()
                alert.messageText = String(localized: "Still transcribing")
                alert.informativeText = String(localized: "The audio is already saved. The transcript is not finished yet.")
                alert.addButton(withTitle: String(localized: "Keep open"))
                alert.addButton(withTitle: String(localized: "Finish in the background"))
                alert.addButton(withTitle: String(localized: "Cancel transcription")).hasDestructiveAction = true
                alert.beginSheetModal(for: window) { response in
                    Task { @MainActor in
                        switch response {
                        case .alertSecondButtonReturn: window.close()
                        case .alertThirdButtonReturn: hub.cancelAll(); service.cancel(); window.close()
                        default: break
                        }
                    }
                }
                return false
            }
            return true
        }
    }

    /// Answers `windowShouldClose` itself and hands every other delegate message to the delegate SwiftUI installed.
    final class CloseProxy: NSObject, NSWindowDelegate {
        private weak var original: NSWindowDelegate?
        private let shouldClose: (NSWindow) -> Bool

        init(original: NSWindowDelegate?, shouldClose: @escaping (NSWindow) -> Bool) {
            self.original = original
            self.shouldClose = shouldClose
        }

        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
        override func forwardingTarget(for selector: Selector!) -> Any? { original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector) }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if original?.windowShouldClose?(sender) == false { return false }
            return shouldClose(sender)
        }
    }
}
