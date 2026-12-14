import AVFoundation
import SwiftUI

/// The Record button of the window toolbar. Pressing it records with the saved choices; its menu changes the inputs, the
/// audio format and the language first. A permission that is off shows as a warning at the top of the menu.
struct RecordButton: View {
    /// The two toolbar items: the toolbar places each on its own, with a spacer between them and the page's controls.
    enum Part { case record, options }

    @Bindable var controller: RecorderController
    var part: Part
    private let settings = TranscriptionSettings.shared

    var body: some View {
        switch part {
        case .record:
            Button { controller.start() } label: { Label("Record", systemImage: "record.circle") }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .labelStyle(.titleAndIcon)
                .disabled(controller.phase != .idle)
                .help("Start a recording (⌘R)")
        case .options:
            options
        }
    }

    /// The choices a recording uses: inputs, format and language.
    private var options: some View {
        Menu {
            if micProblem {
                Button { Task { await fixMicrophone() } } label: {
                    Label(LocalizedStringKey(controller.micPermission == .notDetermined ? "Allow Microphone Access…" : "Microphone Access Is Off…"), systemImage: "exclamationmark.triangle")
                }
            }
            if cameraProblem {
                Button { fixCamera() } label: {
                    Label(LocalizedStringKey(controller.cameraPermission == .notDetermined ? "Allow Camera Access…" : "Camera Access Is Off…"), systemImage: "exclamationmark.triangle")
                }
            }
            if micProblem || cameraProblem { Divider() }

            Section("Microphones") {
                if controller.microphones.isEmpty {
                    Text("No microphone found.")
                }
                ForEach(controller.microphones) { mic in
                    Toggle(mic.name, systemImage: "mic", isOn: Binding(
                        get: { controller.chosenMics.contains(mic.id) },
                        set: { controller.setMic(mic.id, on: $0) }))
                }
            }
            Toggle("Computer audio", systemImage: "speaker.wave.2", isOn: Binding(get: { controller.computerAudioOn }, set: { controller.setComputerAudio($0) }))

            Divider()
            Menu("Camera") {
                Toggle("Record camera", isOn: Binding(get: { controller.webcamOn }, set: { controller.setWebcam($0) }))
                    .disabled(controller.cameras.isEmpty)
                if controller.cameras.isEmpty {
                    Text("No camera found.")
                } else {
                    Picker("Camera", selection: $controller.selectedCamera) {
                        ForEach(controller.cameras) { camera in
                            Text(camera.virtualCamera ? String(localized: "\(camera.name) (virtual)") : camera.name).tag(camera.id)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            Picker("Audio format", selection: $controller.format) {
                Text("Mono").tag(Core.Format.mono)
                Text("Stereo (mic left, computer right)").tag(Core.Format.stereo)
                Text("Separate files").tag(Core.Format.separate)
            }
            Picker("Language", selection: $controller.language) {
                ForEach(settings.languages) { language in Text(Self.languageName(language.code)).tag(language.code) }
            }
        } label: {
            Label("Recording options", systemImage: micProblem || cameraProblem ? "exclamationmark.triangle" : "slider.horizontal.3")
        }
        .menuIndicator(.hidden)
        .disabled(controller.phase != .idle)
        .help("Choose the inputs, audio format and language")
    }

    private var micProblem: Bool { !controller.chosenMics.isEmpty && controller.micPermission != .authorized }
    private var cameraProblem: Bool { controller.webcamOn && !controller.cameras.isEmpty && controller.cameraPermission != .authorized }

    /// Asks macOS the first time; once it has been asked the only way back is System Settings.
    private func fixMicrophone() async {
        if controller.micPermission == .notDetermined {
            await controller.requestMicrophone()
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }

    private func fixCamera() {
        if controller.cameraPermission == .notDetermined {
            controller.requestCamera()
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
        }
    }

    static func languageName(_ code: String) -> String {
        code == "auto" ? String(localized: "Auto-detect") : (Locale.current.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code)
    }
}
