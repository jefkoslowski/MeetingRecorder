import AppKit
import AVFoundation
import Foundation
import Observation

/// One open meeting in one window: its manifest, transcript, waveform and player. Edits write
/// `transcript.md` at once, and a change made outside the app (Finder, a text editor, the
/// transcriber) is read in again.
@MainActor @Observable
final class MeetingModel {
    private(set) var url: URL
    private(set) var info: Core.MeetingInfo?
    private(set) var markdown = ""
    private(set) var turns: [Core.Turn] = []
    private(set) var micPeaks: [Float] = []
    private(set) var computerPeaks: [Float] = []
    private(set) var mixPeaks: [Float] = []
    private(set) var unreadable = false
    var errorMessage: String?
    let player = MeetingPlayer()
    let video = MeetingVideo()
    /// The notes that were open as the meeting was recorded (`notes.md`); empty when there are none.
    private(set) var notes = ""
    private(set) var hasNotesFile = false

    /// The turn being edited in place, so a reload from disk does not replace what is being typed.
    var editingTurn: Int?
    /// The turns that contain the text in the find bar, and the one the bar is on.
    private(set) var matches: [Int] = []
    private(set) var currentMatch: Int?
    /// The turn under the playhead; kept here, and set only when it changes, so only the rows that show it redraw.
    private(set) var currentTurn: Int?
    private var starts: [Int] = []
    private var peaksLoaded: Set<String> = []

    init(url: URL) {
        self.url = url
        player.video = video
        player.onPosition = { [weak self] _ in self?.updateCurrentTurn() }
        reload()
    }

    private func updateCurrentTurn() {
        let index = Core.turnIndex(at: Int(player.position * 1000), starts: starts)
        if index != currentTurn { currentTurn = index }
    }

    var title: String { info?.manifest.title ?? url.lastPathComponent }
    var people: [String] {
        var seen: [String] = []
        for s in info?.manifest.speakers ?? [] where !seen.contains(s) { seen.append(s) }
        return seen
    }
    var chapters: [Core.Chapter] { info?.manifest.chapters ?? [] }
    /// Each chapter's heading goes above the first line that starts at or after it; the core snaps chapters to line starts.
    var chapterHeadings: [Int: Core.Chapter] {
        var found: [Int: Core.Chapter] = [:]
        for chapter in chapters {
            guard let turn = starts.firstIndex(where: { $0 >= chapter.startMs }), found[turn] == nil else { continue }
            found[turn] = chapter
        }
        return found
    }
    var hasVideo: Bool { info?.layout.video != nil }
    /// A meeting recorded with notes open keeps `notes.md`, even while it is empty.
    var hasNotes: Bool { hasNotesFile }
    var transcriptURL: URL { url.appendingPathComponent("transcript.md") }
    var hasTranscript: Bool { FileManager.default.fileExists(atPath: transcriptURL.path) }

    // MARK: Loading

    func moved(to newURL: URL) {
        url = newURL
        peaksLoaded = []
        reload()
    }

    /// Reads the manifest and transcript from the folder. Does nothing to what is on screen when nothing changed.
    func reload() {
        guard let opened = Core.openMeeting(url) else {
            unreadable = true
            return
        }
        unreadable = false
        let first = info == nil
        let layoutChanged = info?.layout.play != opened.layout.play
        info = opened
        let disk = (try? String(contentsOf: transcriptURL, encoding: .utf8)) ?? ""
        if disk != markdown && editingTurn == nil {
            markdown = disk
            refreshTurns()
        }
        if first || layoutChanged {
            player.load(opened.layout.play.map { url.appendingPathComponent($0) })
        }
        video.load(opened.layout.video.map { url.appendingPathComponent($0) })
        let notesFile = url.appendingPathComponent("notes.md")
        let kept = (try? String(contentsOf: notesFile, encoding: .utf8)) ?? ""
        if kept != notes { notes = kept }
        let exists = FileManager.default.fileExists(atPath: notesFile.path)
        if exists != hasNotesFile { hasNotesFile = exists }
        loadPeaks(opened.layout)
    }

    private func refreshTurns() {
        turns = Core.parseTranscript(markdown)
        starts = turns.map(\.startMs)
        updateCurrentTurn()
        updateMatches(keepCurrent: true)
    }

    private func loadPeaks(_ layout: Core.Layout) {
        let wanted: [(String?, ReferenceWritableKeyPath<MeetingModel, [Float]>)] = [
            (layout.mic, \.micPeaks), (layout.computer, \.computerPeaks), (layout.mix, \.mixPeaks),
        ]
        for (file, path) in wanted {
            guard let file, !peaksLoaded.contains(file) else { continue }
            peaksLoaded.insert(file)
            let source = url.appendingPathComponent(file)
            Task { [weak self] in
                let peaks = await WaveformLoader.peaks(of: source)
                self?[keyPath: path] = peaks
            }
        }
    }

    // MARK: Editing the transcript

    /// Applies one edit, writes the file and registers the undo with `undoManager` under `name`.
    @discardableResult
    func apply(_ edit: Core.TranscriptEdit, named name: String, undoManager: UndoManager?) -> Bool {
        guard let new = Core.edit(markdown, edit), new != markdown else { return false }
        replace(markdown, with: new, named: name, undoManager: undoManager)
        return true
    }

    private func replace(_ old: String, with new: String, named name: String, undoManager: UndoManager?) {
        markdown = new
        write(new)
        refreshTurns()
        undoManager?.registerUndo(withTarget: self) { model in
            model.replace(new, with: old, named: name, undoManager: undoManager)
        }
        undoManager?.setActionName(name)
    }

    private func write(_ text: String) {
        do { try text.write(to: transcriptURL, atomically: true, encoding: .utf8) } catch {
            errorMessage = String(localized: "The transcript could not be saved: \(error.localizedDescription)")
        }
    }

    func edit(turn index: Int, text: String, undoManager: UndoManager?) {
        apply(.text(index: index, text), named: String(localized: "Edit Transcript"), undoManager: undoManager)
    }

    func giveToNext(turn index: Int, undoManager: UndoManager?) {
        apply(.giveToNext(index: index, people: people), named: String(localized: "Give to Next Speaker"), undoManager: undoManager)
    }

    func delete(turn index: Int, undoManager: UndoManager?) {
        apply(.delete(index: index), named: String(localized: "Delete Line"), undoManager: undoManager)
    }

    // MARK: Inspector

    /// Renames the meeting's folder, manifest and transcript heading; returns the new folder.
    func rename(to title: String) -> URL? {
        guard title.trimmingCharacters(in: .whitespaces) != self.title else { return nil }
        switch Core.renameMeeting(url, to: title) {
        case .success(let new):
            moved(to: new)
            return new
        case .failure(let error):
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func setSpeaker(_ index: Int, name: String) {
        guard info?.manifest.speakers.indices.contains(index) == true, info?.manifest.speakers[index] != name else { return }
        if case .failure(let error) = Core.setSpeaker(url, index: index, name: name) {
            errorMessage = error.localizedDescription
            return
        }
        if index == 0, info?.manifest.imported == nil { Profile.yourName = name }
        reload()
    }

    func setLanguage(_ code: String) {
        if case .failure(let error) = Core.setLanguage(url, to: code) { errorMessage = error.localizedDescription }
        reload()
    }

    // MARK: Playing from a line

    func play(from turn: Core.Turn) {
        player.seek(to: Double(turn.startMs) / 1000)
        player.play()
    }

    func seek(toMs ms: Int) { player.seek(to: Double(ms) / 1000) }

    // MARK: Find

    var findQuery = "" { didSet { updateMatches(keepCurrent: false) } }

    private func updateMatches(keepCurrent: Bool) {
        let previous = currentMatch
        matches = Core.findTurns(in: markdown, query: findQuery)
        currentMatch = keepCurrent && previous.map(matches.contains) == true ? previous : nil
    }

    /// Moves to the next or previous match, wrapping; the first match after the playhead when none is current yet.
    @discardableResult
    func stepMatch(forward: Bool) -> Int? {
        let from = currentTurn ?? 0
        currentMatch = Core.stepMatch(matches, current: currentMatch, forward: forward, fromLine: from)
        return currentMatch
    }

    // MARK: Copy

    func copyTranscript() {
        guard hasTranscript else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }
}
