import AVFoundation
import SwiftUI

struct OnboardingView: View {
    @Bindable var controller: RecorderController
    @Environment(\.dismiss) private var dismiss
    @State private var systemAudioRequested = false

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("Welcome to Meeting Recorder").font(.title.bold()).multilineTextAlignment(.center)
                Text("It records your microphone and the audio your Mac plays as two separate tracks, and saves them in your Documents folder. Everything stays on this Mac.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                permission(
                    icon: "mic", title: "Microphone", allow: "Allow microphone access",
                    text: "Records your side of the meeting.",
                    granted: controller.micPermission == .authorized,
                    requested: false,
                    denied: controller.micPermission == .denied || controller.micPermission == .restricted,
                    action: { Task { await controller.requestMicrophone() } },
                    settings: "Privacy_Microphone")
                Divider().padding(.leading, 46)
                permission(
                    icon: "speaker.wave.2", title: "System audio", allow: "Allow system audio access",
                    text: "Records what the other people say, from any app. macOS asks once; if you decline, turn it on under Privacy & Security › Screen & System Audio Recording.",
                    granted: false,
                    requested: systemAudioRequested,
                    denied: false,
                    // The first use of the system-audio tap is what makes macOS ask; the sheet's dismissal lets go of it again.
                    action: { systemAudioRequested = true; controller.onboardingDone = true; controller.stopMonitoring(); controller.startMonitoring() },
                    settings: "Privacy_AudioCapture")
            }
            .padding(14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            Button("Continue") {
                controller.onboardingDone = true
                // Creating the folder now makes macOS ask for Documents access here, not at the first save.
                try? FileManager.default.createDirectory(at: RecorderController.meetingsRoot, withIntermediateDirectories: true)
                dismiss()
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).controlSize(.large)
        }
        .padding(28)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func permission(icon: String, title: LocalizedStringKey, allow: LocalizedStringKey, text: LocalizedStringKey, granted: Bool, requested: Bool, denied: Bool, action: @escaping () -> Void, settings: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 32).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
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
                Button("Allow", action: action).accessibilityLabel(Text(allow))
            }
        }
        .padding(.vertical, 10)
    }
}
