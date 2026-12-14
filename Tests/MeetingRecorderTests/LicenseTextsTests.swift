import Foundation
import Testing

// Intent (MER-27, part p-licenses): the Licenses sheet shows the app's license and the libraries' notices, and says which
// file is missing when a copy of the app lacks one, instead of showing an empty sheet.
@Suite struct LicenseTextsTests {
    private func folder(with files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("license-texts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        return dir
    }

    @Test func readsEachFileFromTheBundle() throws {
        let dir = try folder(with: ["LICENSE": "GNU GENERAL PUBLIC LICENSE", "OriginalLicense.txt": "Jankees van Woezik", "ThirdPartyNotices.txt": "FluidAudio 0.18.7"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let texts = LicenseTexts.load { dir.appendingPathComponent($0) }
        #expect(texts == LicenseTexts(license: "GNU GENERAL PUBLIC LICENSE", original: "Jankees van Woezik", libraries: "FluidAudio 0.18.7"))
    }

    @Test func namesTheFileAMissingCopyLacks() throws {
        let dir = try folder(with: ["LICENSE": "GNU GENERAL PUBLIC LICENSE", "OriginalLicense.txt": "Jankees van Woezik"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let texts = LicenseTexts.load { name in FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) ? dir.appendingPathComponent(name) : nil }
        #expect(texts.license == "GNU GENERAL PUBLIC LICENSE")
        #expect(texts.libraries.contains("ThirdPartyNotices.txt"))
        #expect(texts.libraries.contains("github.com/jefkoslowski/MeetingRecorder"))
    }
}
