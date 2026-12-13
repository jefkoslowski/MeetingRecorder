import SwiftUI

/// The progress of a transcription: a native progress bar, the stage, and the recognised lines as they appear, each with its
/// speaker. With Reduce Motion on, lines appear without scrolling animation.
struct TranscriptionProgressView: View {
    var service: TranscriptionService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(service.meetingName).font(.title2.bold()).lineLimit(1)
                switch service.state {
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).multilineTextAlignment(.center)
                case .finished:
                    Label("Transcript saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                default:
                    Text(service.stage).foregroundStyle(.secondary)
                    if let progress = service.progress {
                        ProgressView(value: progress).accessibilityLabel(Text("Transcription progress")).accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
                    } else {
                        ProgressView().progressViewStyle(.linear).accessibilityLabel(Text("Transcription progress"))
                    }
                }
            }
            .padding(.top, 20)

            GroupBox {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(service.lines) { line in
                                LineView(text: line.text).id(line.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }
                    .onChange(of: service.lines.count) {
                        guard let last = service.lines.last?.id else { return }
                        if reduceMotion { proxy.scrollTo(last, anchor: .bottom) } else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) } }
                    }
                }
                .overlay {
                    if service.lines.isEmpty && service.state == .running {
                        Text("Recognised lines appear here as they are heard.").foregroundStyle(.secondary).font(.callout)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack {
                switch service.state {
                case .running:
                    Button("Cancel", role: .cancel) { service.cancel() }
                    Spacer()
                    Button("Keep working in the background") { service.dismiss() }
                case .finished:
                    if let folder = service.folder { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) } }
                    Spacer()
                    Button("Done") { service.dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                default:
                    Spacer()
                    Button("Close") { service.dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding([.horizontal, .bottom])
    }
}

private struct LineView: View {
    var text: String

    var body: some View {
        if let split = text.range(of: ": ") {
            Text("\(Text(text[..<split.lowerBound]).bold())  \(String(text[split.upperBound...]))")
                .textSelection(.enabled)
        } else {
            Text(text)
        }
    }
}

extension TranscriptionService {
    /// Whether the transcription in progress is this meeting's.
    func isTranscribing(_ meeting: URL) -> Bool { isRunning && isSameFolder(meeting) }

    /// A meeting opened from Finder or Spotlight may reach its folder through a link, so paths are compared resolved.
    func isSameFolder(_ meeting: URL) -> Bool {
        folder?.resolvingSymlinksInPath().standardizedFileURL == meeting.resolvingSymlinksInPath().standardizedFileURL
    }

    /// The failure of the last transcription, when it was this meeting's.
    func failure(of meeting: URL) -> String? {
        guard case .failed(let message) = state, isSameFolder(meeting) else { return nil }
        return message
    }
}

/// A transcription in progress, shown where the transcript will be: stage, a progress bar and Cancel. A failure shows
/// its reason with a way to try again.
struct MeetingTranscribingView: View {
    var service: TranscriptionService
    let meeting: URL
    var language: String

    var body: some View {
        VStack(spacing: 16) {
            if let message = service.failure(of: meeting) {
                ContentUnavailableView {
                    Label("The transcription failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { service.dismiss(); service.transcribe(folder: meeting, language: language) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Close") { service.dismiss() }
                }
            } else {
                Label("Transcribing", systemImage: "waveform.badge.magnifyingglass").font(.title3.weight(.semibold))
                VStack(spacing: 8) {
                    Text(service.stage).foregroundStyle(.secondary)
                    Group {
                        if let progress = service.progress {
                            ProgressView(value: progress)
                                .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    .accessibilityLabel(Text("Transcription progress"))
                    .frame(width: 320)
                }
                Button("Cancel", role: .cancel) { service.cancel() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
