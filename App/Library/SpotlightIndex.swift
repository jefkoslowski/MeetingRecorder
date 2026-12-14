import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Indexes each meeting's transcript in Core Spotlight, so a word said in a meeting finds it from Spotlight.
enum SpotlightIndex {
    private static let domain = "com.meetingrecorder.meetings"
    private static let stampsKey = "spotlightStamps"
    private static let queue = DispatchQueue(label: "spotlight-index", qos: .utility)

    /// Indexes the meetings whose transcript changed since last time and forgets the ones that are gone.
    static func update(rows: [Core.LibraryRow]) {
        // The demo's meeting is throwaway; the person's own Spotlight index keeps it after the scratch folder is gone.
        #if DEMO_MODE
        return
        #else
        queue.async {
            var stamps = UserDefaults.standard.dictionary(forKey: stampsKey) as? [String: String] ?? [:]
            let index = CSSearchableIndex.default()
            let gone = stamps.keys.filter { key in !rows.contains { $0.path == key } }
            if !gone.isEmpty {
                index.deleteSearchableItems(withIdentifiers: gone) { _ in }
                gone.forEach { stamps[$0] = nil }
            }
            var items: [CSSearchableItem] = []
            for row in rows {
                let file = row.url.appendingPathComponent("transcript.md")
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
                // The title is part of the stamp so a renamed meeting is indexed again; a meeting without a transcript is found by its title alone.
                let stamp = "\(modified)|\(row.title)"
                guard stamps[row.path] != stamp else { continue }
                let attributes = CSSearchableItemAttributeSet(contentType: .plainText)
                attributes.title = row.title
                attributes.contentCreationDate = Date(timeIntervalSince1970: TimeInterval(row.startedAt))
                attributes.contentURL = file
                if let markdown = try? String(contentsOf: file, encoding: .utf8) { attributes.textContent = Core.plainTranscript(markdown) }
                items.append(CSSearchableItem(uniqueIdentifier: row.path, domainIdentifier: domain, attributeSet: attributes))
                stamps[row.path] = stamp
            }
            if !items.isEmpty { index.indexSearchableItems(items) { _ in } }
            UserDefaults.standard.set(stamps, forKey: stampsKey)
        }
        #endif
    }
}
