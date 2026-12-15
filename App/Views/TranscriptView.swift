import AppKit
import SwiftUI

/// The transcript as columns (time, speaker, text). A click plays from a line; a line under the pointer
/// offers edit in place, give to the next speaker and delete in an overlay that takes no width, and every change can be undone.
struct TranscriptView: View {
    @Bindable var model: MeetingModel
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let service = TranscriptionService.shared

    var body: some View {
        if model.turns.isEmpty {
            empty
        } else {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: TurnRow.gap) {
                    Text("Time").frame(width: TurnRow.timeWidth, alignment: .trailing)
                    Text("Speaker").frame(width: TurnRow.speakerWidth, alignment: .leading)
                    Text("Text").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, TurnRow.margin).padding(.vertical, 6)
                .accessibilityHidden(true)
                Divider()
                list
            }
        }
    }

    /// Without a transcript the page offers the one thing to do; a transcript that exists but is empty offers to make it again.
    private var empty: some View {
        let again = model.hasTranscript
        return ContentUnavailableView {
            Label(again ? "Nothing was said" : "No transcript yet", systemImage: "text.alignleft")
        } description: {
            Text(again ? "No speech was recognized in this meeting." : "Transcribe this meeting to read and search what was said.")
        } actions: {
            Button(again ? "Transcribe Again" : "Transcribe") {
                service.transcribe(folder: model.url, language: model.info?.manifest.language ?? "auto")
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(service.isRunning || model.info?.layout.play.isEmpty != false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let headings = model.chapterHeadings
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.turns) { turn in
                        if let chapter = headings[turn.id] {
                            ChapterHeading(chapter: chapter) { model.seek(toMs: chapter.startMs); model.player.play() }
                        }
                        TurnRow(model: model, turn: turn, undoManager: undoManager)
                            .id(turn.id)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: model.currentTurn) { _, turn in
                guard let turn, model.player.isPlaying, model.editingTurn == nil else { return }
                scroll(proxy, to: turn)
            }
            .onChange(of: model.currentMatch) { _, match in
                if let match { scroll(proxy, to: match) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: Int) {
        if reduceMotion {
            proxy.scrollTo(id, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
        }
    }
}

/// A chapter's title above the line it starts at; a click plays from there.
private struct ChapterHeading: View {
    let chapter: Core.Chapter
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(alignment: .firstTextBaseline, spacing: TurnRow.gap) {
                Text(Core.formatElapsed(chapter.startMs / 1000))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: TurnRow.timeWidth, alignment: .trailing)
                Text(chapter.title).font(.headline)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, TurnRow.margin).padding(.top, 14).padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Chapter: \(chapter.title)")
        .accessibilityHint("Plays from the start of the chapter")
        .accessibilityAddTraits(.isHeader)
    }
}

private struct TurnRow: View {
    static let timeWidth: CGFloat = 56
    static let speakerWidth: CGFloat = 88
    static let gap: CGFloat = 12
    static let margin: CGFloat = 16
    /// The text column never gets narrower: about 40 characters of body text, so a word is never cut mid-word.
    static let textMinWidth: CGFloat = 280

    let model: MeetingModel
    let turn: Core.Turn
    let undoManager: UndoManager?

    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    @FocusState private var rowFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    private var isCurrent: Bool { model.currentTurn == turn.id }
    private var matchState: Int { model.currentMatch == turn.id ? 2 : (model.matches.contains(turn.id) ? 1 : 0) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
            Text(Core.formatElapsed(turn.startMs / 1000))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: Self.timeWidth, alignment: .trailing)
            Text(turn.speaker)
                .font(.callout.weight(.semibold)).foregroundStyle(speakerColor).lineLimit(1)
                .frame(width: Self.speakerWidth, alignment: .leading)
            Group {
                if editing {
                    TextField("Text", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain).focused($focused)
                        .padding(4).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .onSubmit(commit)
                        .onKeyPress(.escape) { cancel(); return .handled }
                        .onChange(of: focused) { _, now in if !now && editing { commit() } }
                } else {
                    Text(Self.highlighted(turn.text, query: model.findQuery)).textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: Self.textMinWidth, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Self.margin).padding(.vertical, 6)
        .overlay(alignment: .topTrailing) { actions }
        .background(background)
        .overlay { if rowFocused { RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 2).padding(.horizontal, 8) } }
        .contentShape(Rectangle())
        .onTapGesture { if !editing { model.play(from: turn) } }
        .onHover { hovering = $0 }
        // The row is a keyboard stop so everything the pointer offers has a key: Return plays, E edits,
        // N gives the line to the next speaker, Delete removes it.
        .focusable(!editing)
        .focused($rowFocused)
        .onKeyPress(.return) { guard !editing else { return .ignored }; model.play(from: turn); return .handled }
        .onKeyPress("e") { guard !editing else { return .ignored }; beginEditing(); return .handled }
        .onKeyPress(.delete) { guard !editing else { return .ignored }; model.delete(turn: turn.id, undoManager: undoManager); return .handled }
        .onKeyPress(.deleteForward) { guard !editing else { return .ignored }; model.delete(turn: turn.id, undoManager: undoManager); return .handled }
        .onKeyPress("n") { guard !editing else { return .ignored }; model.giveToNext(turn: turn.id, undoManager: undoManager); return .handled }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Core.formatElapsed(turn.startMs / 1000)), \(turn.speaker): \(turn.text)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityAction(.default) { model.play(from: turn) }
        .accessibilityAction(named: "Play from here") { model.play(from: turn) }
        .accessibilityAction(named: "Edit") { beginEditing() }
        .accessibilityAction(named: "Give to next speaker") { model.giveToNext(turn: turn.id, undoManager: undoManager) }
        .accessibilityAction(named: "Delete") { model.delete(turn: turn.id, undoManager: undoManager) }
    }

    /// Drawn over the row's top corner, so the text never reflows or loses width when the pointer arrives.
    private var actions: some View {
        HStack(spacing: 2) {
            Button { beginEditing() } label: { Label("Edit", systemImage: "pencil") }
                .help("Edit this line")
            Button { model.giveToNext(turn: turn.id, undoManager: undoManager) } label: { Label("Give to next speaker", systemImage: "person.line.dotted.person") }
                .help("Give this line to the next speaker")
            Button(role: .destructive) { model.delete(turn: turn.id, undoManager: undoManager) } label: { Label("Delete", systemImage: "trash") }
                .help("Delete this line")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .padding(.trailing, Self.margin - 4).padding(.top, 2)
        .opacity((hovering || rowFocused) && !editing ? 1 : 0)
        .allowsHitTesting((hovering || rowFocused) && !editing)
        .accessibilityHidden(true)
    }

    private var background: Color {
        let more = contrast == .increased
        return switch (matchState, isCurrent) {
        case (2, _): Color.yellow.opacity(more ? 0.7 : 0.35)
        case (1, _): Color.yellow.opacity(more ? 0.4 : 0.14)
        case (_, true): Color.accentColor.opacity(more ? 0.35 : 0.18)
        default: Color.clear
        }
    }

    /// Your own side (the microphone's label is You, whatever the name was changed to) is the accent color, as the
    /// microphone lane is; everyone else is orange, as the computer lane is.
    private var speakerColor: Color {
        guard let info = model.info, let index = info.manifest.speakers.firstIndex(of: turn.speaker), info.labels.indices.contains(index) else { return .orange }
        let label = info.labels[index]
        return label == "You" || label.hasPrefix("You ") ? .accentColor : .orange
    }

    private func beginEditing() {
        draft = turn.text
        editing = true
        model.editingTurn = turn.id
        focused = true
    }

    private func commit() {
        guard editing else { return }
        editing = false
        model.editingTurn = nil
        // Lets go of the field editor so Command-Z undoes the edit in the window, not inside the old field.
        NSApp.keyWindow?.makeFirstResponder(nil)
        if draft != turn.text { model.edit(turn: turn.id, text: draft, undoManager: undoManager) }
    }

    private func cancel() {
        editing = false
        model.editingTurn = nil
    }

    /// The text with every match of `query` marked, ignoring case and accents as the core's find does.
    private static func highlighted(_ text: String, query: String) -> AttributedString {
        var out = AttributedString(text)
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return out }
        var from = text.startIndex
        while let found = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            if let lower = AttributedString.Index(found.lowerBound, within: out), let upper = AttributedString.Index(found.upperBound, within: out) {
                out[lower..<upper].backgroundColor = .yellow.opacity(0.6)
                out[lower..<upper].foregroundColor = .black
            }
            from = found.upperBound
        }
        return out
    }
}
