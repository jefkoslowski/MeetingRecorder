import AVFoundation
import SwiftUI

struct OnboardingView: View {
    @Bindable var controller: RecorderController
    @Environment(\.dismiss) private var dismiss
    @State private var systemAudioRequested = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Welcome to Meeting Recorder").font(.largeTitle.bold())
            Text("It records your microphone and the audio your Mac plays as two separate tracks, and saves them in your Documents folder. Everything stays on this Mac.")
                .foregroundStyle(.secondary)

            permission(
                icon: "mic", title: "Microphone",
                text: "Records your side of the meeting.",
                granted: controller.micPermission == .authorized,
                requested: false,
                denied: controller.micPermission == .denied || controller.micPermission == .restricted,
                action: { Task { await controller.requestMicrophone() } },
                settings: "Privacy_Microphone")

            permission(
                icon: "speaker.wave.2", title: "System audio",
                text: "Records what the other people say, from any app. macOS asks once; if you decline, turn it on under Privacy & Security › Screen & System Audio Recording.",
                granted: false,
                requested: systemAudioRequested,
                denied: false,
                action: { systemAudioRequested = true; controller.onboardingDone = true; controller.restartMonitoring() },
                settings: "Privacy_AudioCapture")

            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Continue") {
                    controller.onboardingDone = true
                    // Creating the folder now makes macOS ask for Documents access here, not at the first save.
                    try? FileManager.default.createDirectory(at: RecorderController.meetingsRoot, withIntermediateDirectories: true)
                    controller.restartMonitoring(); dismiss()
                }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).controlSize(.large)
            }
        }
        .padding(28)
        .frame(width: 520, height: 460)
    }

    @ViewBuilder
    private func permission(icon: String, title: LocalizedStringKey, text: LocalizedStringKey, granted: Bool, requested: Bool, denied: Bool, action: @escaping () -> Void, settings: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 32).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if requested {
                // macOS has no way to read the system-audio permission, so this does not claim it was granted.
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Requested").foregroundStyle(.secondary)
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settings)")!)
                    }
                }
            } else if denied {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settings)")!)
                }
            } else {
                Button("Allow", action: action)
            }
        }
    }
}
