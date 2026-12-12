import MeetingKit
import SwiftUI

struct ReadyView: View {
    @Bindable var controller: RecorderController

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $controller.title, prompt: Text("Meeting"))
                Picker("Audio format", selection: $controller.format) {
                    Text("Mono").tag(Format.mono)
                    Text("Stereo (mic left, computer right)").tag(Format.stereo)
                    Text("Separate files").tag(Format.separate)
                }
                Picker("Language", selection: $controller.language) {
                    ForEach(Languages.all, id: \.self) { code in Text(Self.languageName(code)).tag(code) }
                }
            }
            Section("Inputs") {
                if controller.microphones.isEmpty {
                    Text("No microphone found.").foregroundStyle(.secondary)
                }
                ForEach(controller.microphones) { mic in
                    HStack(spacing: 12) {
                        Toggle(mic.name, isOn: Binding(
                            get: { controller.chosenMics.contains(mic.id) },
                            set: { on in
                                if on { controller.chosenMics.insert(mic.id) } else { controller.chosenMics.remove(mic.id) }
                                controller.restartMonitoring()
                            }))
                        Spacer(minLength: 8)
                        if let wave = controller.waves["mic-\(mic.id)"] {
                            WaveView(history: wave).frame(width: 150, height: 24)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Label("Computer audio", systemImage: "speaker.wave.2")
                    Spacer(minLength: 8)
                    if let wave = controller.waves["computer"] { WaveView(history: wave, tint: .green).frame(width: 150, height: 24) }
                }
                if controller.computerAudioSilent { SystemAudioHint() }
            }
            if let saved = controller.lastSaved {
                Section {
                    LabeledContent("Saved") {
                        Button("Show in Finder") { controller.reveal(saved) }.buttonStyle(.link)
                    }
                    Text(saved.lastPathComponent).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            Button { controller.start() } label: {
                Label("Start", systemImage: "record.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .tint(.red)
            .keyboardShortcut("r", modifiers: .command)
            .padding()
            .disabled(controller.chosenMics.isEmpty && controller.waves["computer"] == nil)
        }
        .onAppear { controller.startMonitoring() }
        .onDisappear { controller.stopMonitoring() }
    }

    static func languageName(_ code: String) -> String {
        code == "auto" ? String(localized: "Auto-detect") : (Locale.current.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code)
    }
}

/// Shown when the computer audio has been digitally silent: either nothing is
/// playing or the system-audio permission is missing, and macOS cannot tell us which.
struct SystemAudioHint: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("No computer audio heard yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("If something is playing, allow Meeting Recorder to record system audio: open System Settings › Privacy & Security › Screen & System Audio Recording, and turn on Meeting Recorder under System Audio Recording Only.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Open System Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
            }
        }
    }
}
