import Foundation

/// The texts the Licenses sheet shows. The app bundle carries all three files: the GPL asks that every copy come with its
/// text, and the libraries' licenses ask for their notices to travel with it.
struct LicenseTexts: Equatable, Sendable {
    var license: String
    var original: String
    var libraries: String

    static let repository = "github.com/jefkoslowski/MeetingRecorder"

    /// `locate` finds a bundled file by name; a missing or unreadable file shows a sentence that says which one, so the
    /// sheet is never empty.
    static func load(locate: (String) -> URL?) -> LicenseTexts {
        func read(_ file: String) -> String {
            if let url = locate(file), let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text }
            return String(localized: "This copy of Meeting Recorder is missing \(file). The source code at \(repository) has it.")
        }
        return LicenseTexts(license: read("LICENSE"), original: read("OriginalLicense.txt"), libraries: read("ThirdPartyNotices.txt"))
    }

    static func loadFromBundle() -> LicenseTexts {
        load { Bundle.main.url(forResource: $0, withExtension: nil) }
    }
}
