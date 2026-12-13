import Foundation
import Observation

/// Every meeting folder under the meetings root, newest first and grouped by day. The folders are the
/// source of truth: this only reads them, again whenever Finder or anything else changes them.
@MainActor @Observable
final class LibraryModel {
    static let shared = LibraryModel()

    struct Day: Identifiable {
        var id: String
        var rows: [Core.LibraryRow]
        var date: Date? { Self.parse(id) }

        private static func parse(_ key: String) -> Date? {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
    }

    let root: URL
    private(set) var rows: [Core.LibraryRow] = []
    private(set) var days: [Day] = []
    /// Counts each reload, so an open meeting can check whether its folder changed.
    private(set) var generation = 0
    private var watcher: FolderWatcher?
    private var reloading = false
    private var again = false

    init(root: URL = RecorderController.meetingsRoot) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
        watcher = FolderWatcher(folder: root) { [weak self] in Task { @MainActor in self?.reload() } }
    }

    func reload() {
        guard !reloading else { again = true; return }
        reloading = true
        let root = root
        Task {
            let rows = await Task.detached(priority: .utility) { Core.library(root: root) }.value
            apply(rows)
            reloading = false
            if again { again = false; reload() }
        }
    }

    private func apply(_ new: [Core.LibraryRow]) {
        generation += 1
        if new != rows {
            rows = new
            days = Dictionary(grouping: new, by: \.day).map { Day(id: $0.key, rows: $0.value) }.sorted { $0.id > $1.id }
            SpotlightIndex.update(rows: new)
        }
    }
}
