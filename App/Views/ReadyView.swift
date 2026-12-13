import SwiftUI

struct ReadyView: View {
    @Bindable var controller: RecorderController
    private let settings = TranscriptionSettings.shared
    private let models = ModelManager.shared
    private let transcription = TranscriptionService.shared

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $controller.title, prompt: Text("Meeting"))
                Picker("Audio format", selection: $controller.format) {
                    Text("Mono").tag(Core.Format.mono)
                    Text("Stereo (mic left, computer right)").tag(Core.Format.stereo)
                    Text("Separate files").tag(Core.Format.separate)
                }
                Picker("Language", selection: $controller.language) {
                    ForEach(settings.languages) { language in Text(Self.languageName(language.code)).tag(language.code) }
                }
            }
            if models.status(of: settings.engine, language: controller.language) != .ready {
                Section { ModelBanner(language: controller.language) }
            }
            if transcription.isRunning {
                Section {
                    LabeledContent("Transcribing “\(transcription.meetingName)”") {
                        Button("Show") { transcription.showing = true }
                    }
                    if let progress = transcription.progress { ProgressView(value: progress) } else { ProgressView().progressViewStyle(.linear) }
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
                            set: { controller.setMic(mic.id, on: $0) }))
                        Spacer(minLength: 8)
                        if let wave = controller.waves["mic-\(mic.id)"] {
                            WaveView(history: wave).frame(width: 150, height: 24)
                        }
                    }
                }
                if !controller.chosenMics.isEmpty && controller.micPermission != .authorized {
                    MicrophoneHint(asked: controller.micPermission != .notDetermined) { Task { await controller.requestMicrophone() } }
                }
                ForEach(controller.silentMics, id: \.self) { MicrophoneSilentHint(name: $0) }
                HStack(spacing: 12) {
                    Toggle(isOn: Binding(get: { controller.computerAudioOn }, set: { controller.setComputerAudio($0) })) {
                        Label("Computer audio", systemImage: "speaker.wave.2")
                    }
                    Spacer(minLength: 8)
                    if let wave = controller.waves["computer"] { WaveView(history: wave, tint: .green).frame(width: 150, height: 24) }
                }
                if controller.computerAudioSilent || controller.computerAudioFailure != nil { SystemAudioHint(failure: controller.computerAudioFailure) }
            }
            StartActionsSection()
            Section("Camera") {
                WebcamRow(controller: controller)
            }
            if let saved = controller.lastSaved {
                Section {
                    LabeledContent("Saved") {
                        Button("Show in Finder") { controller.reveal(saved) }.buttonStyle(.link)
                    }
                    Text(saved.lastPathComponent).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    if !transcription.isRunning {
                        Button("Transcribe again") { transcription.transcribe(folder: saved, language: controller.language) }
                    }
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
            .disabled(controller.chosenMics.isEmpty && !controller.computerAudioOn)
        }
        .onAppear { controller.readyVisible = true; controller.startMonitoring() }
        .task { await models.refresh() }
        .onDisappear { controller.readyVisible = false; controller.releaseInputsIfIdle() }
    }

    static func languageName(_ code: String) -> String {
        code == "auto" ? String(localized: "Auto-detect") : (Locale.current.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code)
    }
}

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

/// The actions the user chose to show here: they run before there is a meeting, in the home folder.
private struct StartActionsSection: View {
    private let store = ActionsStore.shared

    var body: some View {
        if !store.startActions.isEmpty {
            Section("Actions") {
                ForEach(store.startActions) { action in
                    Button { Task { await store.runFromStart(action) } } label: {
                        Label(action.name, systemImage: action.kind == .shortcut ? "square.stack.3d.up" : "terminal")
                    }
                    .disabled(store.startResult?.state == .running)
                }
                if let result = store.startResult {
                    ActionResultStrip(result: result) { store.dismissStart() }
                        .listRowInsets(EdgeInsets())
                }
            }
        }
    }
}
