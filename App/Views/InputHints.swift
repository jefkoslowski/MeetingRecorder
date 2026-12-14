import SwiftUI

/// Shown when the computer audio has been digitally silent: either nothing is
/// playing or the system-audio permission is missing, and macOS cannot tell us which.
struct SystemAudioHint: View {
    /// Why capturing failed, when the tap itself reports it; silence alone says nothing about the cause.
    var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure {
                Label("Computer audio is not being recorded", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(failure).font(.callout).foregroundStyle(.secondary)
            } else {
                Label("No computer audio heard yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("If something is playing, allow Meeting Recorder to record system audio: open System Settings › Privacy & Security › Screen & System Audio Recording, and turn on Meeting Recorder under System Audio Recording Only.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                }
            }
        }
    }
}

/// Shown beside a ticked microphone that the app may not use: it is skipped, so a recording would have no voice of the user.
struct MicrophoneHint: View {
    /// True once macOS has been asked, so the only way back is System Settings.
    var asked: Bool
    var allow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Your microphone is not being recorded", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            if asked {
                Text("Microphone access is off, so recordings do not include your voice. Turn on Meeting Recorder under System Settings › Privacy & Security › Microphone.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            } else {
                Text("Allow Meeting Recorder to use the microphone, or recordings will not include your voice.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Allow", action: allow)
            }
        }
    }
}

/// Shown when a ticked microphone delivers only digital silence, so a recording would hold no voice from it.
/// Seen with a Bluetooth headset whose microphone stayed silent while another device was the output, so the hint offers that as something to try, not as the cause.
struct MicrophoneSilentHint: View {
    var name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("No sound from \(name)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("This microphone is sending silence. If it is a Bluetooth headset, it may need to be the sound output too: choose it under System Settings › Sound › Output, or pick another microphone.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Shown once microphone access is on but the recording began without it: it cannot be added to a recording in progress.
struct MicrophoneLateHint: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("This recording has no microphone", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("Microphone access is on now, but this recording started without it, so your voice is not in it. Stop, then start a new recording to include your voice.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
