import SwiftUI

/// The meeting in the detail column: the player on top, the transcript below.
struct MeetingDetailView: View {
    @Bindable var model: MeetingModel
    @Binding var inspectorShown: Bool
    @Binding var selection: ClosedRange<Double>?
    let onSaveSelection: () -> Void

    var body: some View {
        Group {
            if model.unreadable {
                ContentUnavailableView("This meeting is no longer there", systemImage: "folder.badge.questionmark",
                                       description: Text("Its folder was moved or deleted."))
            } else {
                VStack(spacing: 0) {
                    PlayerHeader(model: model, selection: $selection, onSaveSelection: onSaveSelection)
                    Divider()
                    if let result = ActionsStore.shared.results[model.url.path] {
                        ActionResultStrip(result: result) { ActionsStore.shared.dismiss(model.url) }
                        Divider()
                    }
                    HStack(spacing: 0) {
                        TranscriptView(model: model)
                            .overlay(alignment: .bottomTrailing) {
                                if model.hasVideo { VideoCorner(video: model.video) }
                            }
                        if model.hasNotes {
                            Divider()
                            MeetingNotesPane(notes: model.notes)
                                .frame(minWidth: 220, idealWidth: 300, maxWidth: 380)
                        }
                    }
                }
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        guard let m = model.info?.manifest else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(m.startedAt)).formatted(date: .abbreviated, time: .shortened)
        return m.durationSecs > 0 ? "\(date) · \(Core.formatElapsed(m.durationSecs))" : date
    }
}

private struct PlayerHeader: View {
    @Bindable var model: MeetingModel
    @Binding var selection: ClosedRange<Double>?
    let onSaveSelection: () -> Void

    var body: some View {
        let player = model.player
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                laneLabel("Microphone")
                MeetingWaveform(
                    micPeaks: model.micPeaks, computerPeaks: model.computerPeaks, mixPeaks: model.mixPeaks,
                    duration: player.duration, position: player.position, chapters: model.chapters, selection: $selection,
                    onSeek: { player.seek(to: $0) }
                )
                .frame(height: 84)
                laneLabel("Computer audio")
            }
            HStack(spacing: 14) {
                Button { player.skip(by: -15) } label: { Label("Back 15 seconds", systemImage: "gobackward.15") }
                Button { player.toggle() } label: {
                    Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 28)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.circle)
                Button { player.skip(by: 15) } label: { Label("Forward 15 seconds", systemImage: "goforward.15") }
                Text("\(Core.formatElapsed(Int(player.position))) / \(Core.formatElapsed(Int(player.duration)))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if let range = selection {
                    Text("Selected \(Core.formatElapsed(Int(range.lowerBound)))–\(Core.formatElapsed(Int(range.upperBound)))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Save as New Meeting…", action: onSaveSelection).buttonStyle(.bordered).labelStyle(.titleOnly)
                    Button { selection = nil } label: { Label("Clear selection", systemImage: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            if let failure = player.failure {
                Text(failure).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    private func laneLabel(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
    }
}

/// What the last action did: the last line it printed, an Open button when that line had a link, or why it failed.
struct ActionResultStrip: View {
    let result: ActionResult
    let dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 10) {
            switch result.state {
            case .running:
                ProgressView().controlSize(.small)
                Text("Running \(result.name)…")
            case .done(let outcome):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text(outcome.message.isEmpty ? String(localized: "\(result.name) is done") : outcome.message)
                if let link = outcome.url.flatMap(URL.init(string:)) {
                    Button("Open") { openURL(link) }
                }
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("\(result.name) failed: \(why)")
            }
            Spacer(minLength: 0)
            if result.state != .running {
                Button { dismiss() } label: { Label("Dismiss", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
        .font(.callout).lineLimit(2)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }
}

/// The webcam picture, small in a corner of the transcript. It follows the player; it has no controls of its own.
private struct VideoCorner: View {
    let video: MeetingVideo

    var body: some View {
        VideoSurface(player: video.player)
            .frame(width: 224, height: 126)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(16)
            .accessibilityLabel(Text("Webcam video"))
    }
}

/// The notes kept with the meeting, read beside the transcript.
private struct MeetingNotesPane: View {
    let notes: String

    var body: some View {
        VStack(spacing: 0) {
            Text("Meeting notes").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 6)
            Divider()
            NotesTextView(mode: .reading(notes))
        }
    }
}
