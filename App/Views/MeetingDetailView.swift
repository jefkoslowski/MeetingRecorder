import SwiftUI

/// The meeting in the detail column: the player on top, the transcript below.
struct MeetingDetailView: View {
    @Bindable var model: MeetingModel
    private let service = TranscriptionService.shared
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
                    content(busy: service.isTranscribing(model.url) || service.failure(of: model.url) != nil)
                }
            }
        }
        // On the page itself, not on the transcript: the transcript is not on screen while transcribing. The transcript is
        // read from the folder, and the progress view is not left on the recorder page as well.
        .onChange(of: service.state, initial: true) { finishTranscription() }
        // The page stays mounted when another meeting is opened, so a meeting that finished meanwhile is checked on arrival.
        .onChange(of: model.url) { finishTranscription() }
        .frame(minWidth: Self.transcriptMinWidth)
        .navigationTitle(model.title)
        .navigationSubtitle(subtitle)
    }

    /// The transcript, the progress of a transcription in its place, or the notes kept with the meeting beside or below it.
    private func content(busy: Bool) -> some View {
        GeometryReader { geometry in
            // Notes beside the transcript only when the transcript keeps its minimum column; otherwise they go below it.
            let beside = geometry.size.width >= Self.transcriptMinWidth + Self.notesMinWidth + 1
            let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                main(busy: busy)
                    .frame(minWidth: Self.transcriptMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                if model.hasNotes {
                    Divider()
                    MeetingNotesPane(notes: model.notes)
                        .frame(minWidth: beside ? Self.notesMinWidth : nil, idealWidth: beside ? 300 : nil, maxWidth: beside ? 380 : .infinity,
                               minHeight: beside ? nil : 90, idealHeight: beside ? nil : 130, maxHeight: beside ? .infinity : 180)
                }
            }
        }
    }

    private func finishTranscription() {
        guard service.state == .finished, service.isSameFolder(model.url) else { return }
        service.dismiss()
        model.reload()
    }

    @ViewBuilder
    private func main(busy: Bool) -> some View {
        if busy {
            MeetingTranscribingView(service: service, meeting: model.url, language: model.info?.manifest.language ?? "auto")
        } else {
            TranscriptView(model: model)
                .overlay(alignment: .bottomTrailing) {
                    if model.hasVideo { VideoCorner(video: model.video) }
                }
        }
    }

    /// The detail column's minimum width, which the window's own minimum follows: with the sidebar and inspector open the
    /// window cannot be made narrower than they and this column together; with them hidden it can.
    static let transcriptMinWidth: CGFloat = 480
    static let notesMinWidth: CGFloat = 220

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

    private static let waveformHeight: CGFloat = 84
    /// Microphone and computer audio kept apart give two lanes; a single file (a mix, or an import) gives one.
    private var twoLanes: Bool { model.info?.layout.mic != nil && model.info?.layout.computer != nil }

    var body: some View {
        let player = model.player
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                lanes
                MeetingWaveform(
                    micPeaks: model.micPeaks, computerPeaks: model.computerPeaks, mixPeaks: model.mixPeaks,
                    duration: player.duration, position: player.position, chapters: model.chapters, twoLanes: twoLanes, selection: $selection,
                    onSeek: { player.seek(to: $0) }
                )
                .frame(height: Self.waveformHeight)
            }
            HStack(spacing: 18) {
                Button { player.skip(by: -15) } label: { Label("Back 15 seconds", systemImage: "gobackward.15").font(.title2) }
                    .help("Back 15 seconds")
                Button { player.toggle() } label: {
                    Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 28)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.circle)
                Button { player.skip(by: 15) } label: { Label("Forward 15 seconds", systemImage: "goforward.15").font(.title2) }
                    .help("Forward 15 seconds")
                Text("\(Core.formatElapsed(Int(player.position))) / \(Core.formatElapsed(Int(player.duration)))")
                    .font(.body.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if let range = selection {
                    Text("Selected \(Core.formatElapsed(Int(range.lowerBound)))–\(Core.formatElapsed(Int(range.upperBound)))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Save as New Meeting…", action: onSaveSelection).buttonStyle(.bordered).labelStyle(.titleOnly)
                    Button { selection = nil } label: { Label("Clear selection", systemImage: "xmark.circle.fill") }
                        .buttonStyle(.borderless).font(.title3)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            if let failure = player.failure {
                Text(failure).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    /// Each lane named beside it, in the color it is drawn in.
    private var lanes: some View {
        VStack(alignment: .leading, spacing: 0) {
            if twoLanes {
                laneLabel("Microphone", symbol: "mic.fill", color: .accentColor, height: Self.waveformHeight / 2)
                laneLabel("Computer audio", symbol: "desktopcomputer", color: .orange, height: Self.waveformHeight / 2)
            } else {
                laneLabel("Audio", symbol: "waveform", color: .accentColor, height: Self.waveformHeight)
            }
        }
        // As wide as the longest label in the language and text size in use, so none is cut and a single label leaves no gap.
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityHidden(true)
    }

    private func laneLabel(_ text: LocalizedStringKey, symbol: String, color: Color, height: CGFloat) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout).foregroundStyle(color)
            .labelStyle(LaneLabelStyle())
            .frame(height: height, alignment: .leading)
    }
}

/// An icon in a fixed-width slot, so the names line up whichever symbol they have.
private struct LaneLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.frame(width: 18)
            configuration.title.lineLimit(1)
        }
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
            Text("Meeting notes").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No notes were kept with this meeting.").foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NotesTextView(mode: .reading(notes))
            }
        }
    }
}
