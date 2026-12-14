import AppKit
import Foundation

/// Hooks for scripts/update-restart-proof.sh. Compiled only into the proof build (the UPDATE_PROOF flag); a normal build has none.
@MainActor
enum UpdateProof {
    #if UPDATE_PROOF
    static func install(on updater: Updater) {
        let env = ProcessInfo.processInfo.environment
        if let opener = env["MR_UPDATE_OPENER"] { updater.opener = opener }
        if let seconds = env["MR_UPDATE_CONFIRM_SECONDS"].flatMap(Int.init) { updater.confirmSeconds = seconds }
        // Stands in for a recording or a transcription, so the proof can show the app's own wiring holds an update back.
        switch env["MR_UPDATE_BUSY"] {
        case "recording": updater.activity = { (true, false) }
        case "transcribing": updater.activity = { (false, true) }
        default: break
        }
        // Stands in for a person: reports what the dialog shows, then presses its first button. Everything after it is the real install.
        updater.onDialog = { alert in
            let icon = alert.icon
            print("dialog: \(alert.messageText) | icon is the app icon: \(icon === NSApp.applicationIconImage) | first button: \(alert.buttons.first?.title ?? "")")
            fflush(stdout)
            guard alert.buttons.first?.title == String(localized: "Restart to Update") else { return }
            let timer = Timer(timeInterval: 0.5, repeats: false) { _ in
                MainActor.assumeIsolated {
                    print("pressing \(alert.buttons.first?.title ?? "")"); fflush(stdout)
                    alert.buttons.first?.performClick(nil)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    #else
    static func install(on updater: Updater) {}
    #endif
}
