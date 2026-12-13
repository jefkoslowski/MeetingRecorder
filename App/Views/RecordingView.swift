import SwiftUI

/// Where a Discard asked for outside the recording view (the Recording menu) waits for the window's confirmation.
@MainActor @Observable
final class DiscardRequest {
    static let shared = DiscardRequest()
    var asking = false
}

/// The recording in the detail column: its name, a Recording or Paused badge, the clock, one meter per input and the
/// controls. Saving shows in the same place, so the page never goes blank between Stop and the new meeting.
struct RecordingView: View {
    @Bindable var controller: RecorderController
    private let models = ModelManager.shared
    private let settings = TranscriptionSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var saving: Bool { controller.phase == .saving }
    private var paused: Bool { controller.phase == .paused }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header
                meters
                banners
                controls
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 24).padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .task { await models.refresh() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            TextField("Name", text: $controller.title, prompt: Text("Meeting"))
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .disabled(saving)
                .accessibilityLabel(Text("Name"))
            Label(LocalizedStringKey(saving ? "Saving…" : (paused ? "Paused" : "Recording")),
                  systemImage: saving ? "arrow.down.circle.fill" : (paused ? "pause.circle.fill" : "record.circle.fill"))
                .font(.callout.weight(.medium))
                .foregroundStyle(saving || paused ? Color.secondary : Color.red)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.quaternary, in: .capsule)
            Text(controller.clock)
                .font(.system(size: 64, weight: .light, design: .rounded)).monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .accessibilityLabel(Text("Elapsed time \(controller.clock)"))
        }
    }

    /// Saving has let go of the inputs, so there is nothing to meter or toggle then.
    @ViewBuilder
    private var meters: some View {
        if !saving, !controller.inputNames.isEmpty || !controller.cameras.isEmpty { meterBox }
    }

    private var meterBox: some View {
        GroupBox {
            VStack(spacing: 0) {
                let inputs = controller.inputNames
                ForEach(Array(inputs.enumerated()), id: \.element.id) { index, input in
                    if index > 0 { Divider() }
                    HStack(spacing: 12) {
                        Label(input.name, systemImage: input.id == "computer" ? "speaker.wave.2" : "mic").lineLimit(1)
                        Spacer(minLength: 12)
                        if let wave = controller.waves[input.id] {
                            WaveView(history: wave, tint: input.id == "computer" ? .orange : .accentColor, frozen: paused || saving)
                                .frame(width: 180, height: 24)
                        }
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("\(input.name) level"))
                    .accessibilityValue(paused ? Text("Paused") : Text("\(Int(((controller.waves[input.id]?.last ?? 0) * 100).rounded())) percent"))
                }
                if !controller.cameras.isEmpty {
                    if !inputs.isEmpty { Divider() }
                    WebcamRow(controller: controller).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    /// Problems with the inputs, and the missing speech model, as banners above the controls.
    @ViewBuilder
    private var banners: some View {
        if !saving {
            VStack(spacing: 12) {
                if !controller.chosenMics.isEmpty && controller.micPermission != .authorized {
                    Banner { MicrophoneHint(asked: controller.micPermission != .notDetermined) { Task { await controller.requestMicrophone() } } }
                } else if !controller.chosenMics.isEmpty && !controller.inputNames.contains(where: { $0.id != "computer" }) {
                    // Access came after the recording began, and a recording in progress cannot add an input.
                    Banner { MicrophoneLateHint() }
                }
                if paused == false {
                    ForEach(controller.silentMics, id: \.self) { name in Banner { MicrophoneSilentHint(name: name) } }
                    if controller.computerAudioSilent || controller.computerAudioFailure != nil {
                        Banner { SystemAudioHint(failure: controller.computerAudioFailure) }
                    }
                }
                if models.status(of: settings.engine, language: controller.language) != .ready {
                    Banner(tint: .accentColor) { ModelBanner(language: controller.language) }
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            if saving {
                ProgressView().controlSize(.regular)
            } else {
                HStack(spacing: 12) {
                    Button { controller.togglePause() } label: {
                        Label(LocalizedStringKey(paused ? "Resume" : "Pause"), systemImage: paused ? "play.fill" : "pause.fill").frame(minWidth: 90)
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("p", modifiers: [.control, .command])
                    Button { controller.stop() } label: {
                        Label("Stop", systemImage: "stop.fill").frame(minWidth: 90)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .keyboardShortcut(".", modifiers: .command)
                }
                .controlSize(.large)
                Button("Discard Recording…", role: .destructive) { DiscardRequest.shared.asking = true }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
        }
    }
}

/// A notice inside the recording view: an icon-led block on a tinted rounded background.
private struct Banner<Content: View>: View {
    var tint: Color = .orange
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(tint.opacity(0.12), in: .rect(cornerRadius: 12))
    }
}
