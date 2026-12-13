import SwiftUI

struct RecordingView: View {
    @Bindable var controller: RecorderController
    @State private var confirmDiscard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text(controller.clock)
                    .font(.system(size: 64, weight: .light, design: .rounded)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .accessibilityLabel(Text("Elapsed time \(controller.clock)"))
                Label(controller.phase == .paused ? "Paused" : "Recording", systemImage: controller.phase == .paused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(controller.phase == .paused ? Color.secondary : Color.red)
            }
            .padding(.top, 24)

            GroupBox {
                VStack(spacing: 12) {
                    ForEach(controller.inputNames, id: \.id) { input in
                        HStack(spacing: 12) {
                            Text(input.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if let wave = controller.waves[input.id] {
                                WaveView(history: wave, tint: input.id == "computer" ? .green : .accentColor, frozen: controller.phase == .paused)
                                    .frame(width: 180, height: 24)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("\(input.name) level"))
                        .accessibilityValue(controller.phase == .paused ? Text("Paused") : Text("\(Int(((controller.waves[input.id]?.last ?? 0) * 100).rounded())) percent"))
                    }
                    if controller.cameras.isEmpty == false { WebcamRow(controller: controller, showsPicker: false) }
                    if controller.phase == .recording { ForEach(controller.silentMics, id: \.self) { MicrophoneSilentHint(name: $0) } }
                    if (controller.computerAudioSilent || controller.computerAudioFailure != nil) && controller.phase == .recording { SystemAudioHint(failure: controller.computerAudioFailure) }
                }
            }
            .padding(.horizontal)

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button { controller.togglePause() } label: {
                    Label(controller.phase == .paused ? "Resume" : "Pause", systemImage: controller.phase == .paused ? "play.fill" : "pause.fill")
                }
                .keyboardShortcut("p", modifiers: [.control, .command])
                Button(role: .destructive) { confirmDiscard = true } label: { Label("Discard", systemImage: "trash") }
                Button { controller.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .keyboardShortcut(".", modifiers: .command)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.bottom)
        }
        .alert("Discard this recording?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { controller.discard() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The audio recorded so far will be deleted. This cannot be undone.")
        }
    }
}
