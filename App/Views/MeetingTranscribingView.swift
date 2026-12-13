import SwiftUI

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
