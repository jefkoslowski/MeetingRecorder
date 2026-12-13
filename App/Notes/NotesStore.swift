import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// The meeting notes open beside the recorder: a Markdown file the user wrote or a new empty one. Every
/// edit is written back to the file at once, so whoever wrote the notes reads what was meant to be said.
/// A recording made with the notes open keeps a copy of them as `notes.md` in its meeting folder.
@MainActor @Observable
final class NotesStore {
    static let shared = NotesStore()

    /// The file the notes are saved to; nil while the panel is closed.
    private(set) var url: URL?
    /// What the editor holds. Set by the editor on every edit and by `open`.
    private(set) var text = ""
    /// Which paragraph is lit, as "3 / 7" for the footer; nil with no paragraph.
    private(set) var position: (index: Int, count: Int)?
    /// Bumped when `open` replaces the text, so the editor loads it again.
    private(set) var loadCount = 0
    /// Bumped when notes are opened from the menu, so a window can bring the recorder forward.
    private(set) var openCount = 0
    var errorMessage: String?
    /// The notes that were open before the panel was closed, for the button to bring back.
    private var last: URL?
    /// Set by the editor: moves the cursor to the next or previous paragraph.
    @ObservationIgnored var jumper: ((Bool) -> Void)?

    var isOpen: Bool { url != nil }

    /// Opens a new empty note: a file of the app's own, emptied each time, so it starts blank.
    func openNew() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Recorder", isDirectory: true)
        let file = support.appendingPathComponent("notes.md")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try Data().write(to: file)
        } catch {
            errorMessage = String(localized: "The notes could not be created: \(error.localizedDescription)")
            return
        }
        open(file)
    }

    func open(_ file: URL) {
        do {
            text = try String(contentsOf: file, encoding: .utf8)
        } catch {
            errorMessage = String(localized: "The notes could not be opened: \(error.localizedDescription)")
            return
        }
        url = file
        position = nil
        loadCount += 1
        openCount += 1
    }

    /// Asks which Markdown or text file to open.
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md"), .plainText].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the notes to read from while recording.")
        if panel.runModal() == .OK, let file = panel.url { open(file) }
    }

    func close() {
        last = url
        url = nil
        position = nil
    }

    /// The button beside the recorder: closes the notes, or brings back the ones that were open, or starts new ones.
    func toggle() {
        if isOpen { close() } else if let last { open(last) } else { openNew() }
    }

    /// The editor reports each edit; the file is written before this returns.
    func edited(_ new: String) {
        text = new
        guard let url else { return }
        do { try new.write(to: url, atomically: true, encoding: .utf8) } catch {
            errorMessage = String(localized: "The notes could not be saved: \(error.localizedDescription)")
        }
    }

    func setPosition(_ value: (index: Int, count: Int)?) {
        if position?.index != value?.index || position?.count != value?.count { position = value }
    }

    func jump(forward: Bool) { jumper?(forward) }

    /// Writes the notes as they stand into `folder` as `notes.md`, when they are open.
    func keepCopy(in folder: URL) {
        guard isOpen else { return }
        try? text.write(to: folder.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    }
}
