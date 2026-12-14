import AppKit
import Foundation
import Observation

/// Where updates come from and who signs them. Release builds hold both in Info.plist; a build from source holds neither and never
/// looks for updates.
struct UpdateConfig {
    var feed: URL?
    var key: String?
    /// Only a proof build may use `file:` and `http:` addresses and scratch folders.
    var allowLocal = false
    var current: String
    var bundleID: String
    /// The app that is replaced.
    var target: URL
    /// Holds the downloaded copy, the confirmation the new app writes and the rollback note. Outside the app being swapped.
    var dataDir: URL

    var isConfigured: Bool { Core.updateConfigured(feed: feed?.absoluteString, key: key, allowLocal: allowLocal) }

    static func fromBundle() -> UpdateConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        var feed = info["MeetingRecorderUpdateFeed"] as? String
        var key = info["MeetingRecorderUpdatePublicKey"] as? String
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Meeting Recorder", isDirectory: true)
        var dataDir = support
        var allowLocal = false
        #if UPDATE_PROOF
        // The update proof points a scratch copy at a local signed list and scratch folders; a normal build has none of this.
        let env = ProcessInfo.processInfo.environment
        if let f = env["MR_UPDATE_FEED"], let k = env["MR_UPDATE_KEY"], let d = env["MR_UPDATE_DATA_DIR"] {
            feed = f; key = k; dataDir = URL(fileURLWithPath: d); allowLocal = true
        }
        #endif
        return UpdateConfig(feed: feed.flatMap(URL.init(string:)), key: key, allowLocal: allowLocal, current: (info["CFBundleShortVersionString"] as? String) ?? "0",
                            bundleID: Bundle.main.bundleIdentifier ?? "", target: Bundle.main.bundleURL, dataDir: dataDir)
    }
}

struct UpdateError: Error, Equatable {
    let message: String
    /// The update is fine and only waits for a recording or a transcription to end.
    var waiting = false
    init(_ message: String, waiting: Bool = false) { self.message = message; self.waiting = waiting }
}

/// Looks for, downloads, checks and installs new versions. Nothing is sent but the requests for the list, its signature and the DMG.
@MainActor @Observable
final class Updater {
    static let shared = Updater(config: .fromBundle())

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Core.UpdateRelease)
        case downloading(Core.UpdateRelease)
        case ready(Core.UpdateRelease)
        case failed(String)
    }

    static let automaticKey = "updateChecksAutomatically"
    /// On unless the person turned it off.
    static var automaticChecks: Bool {
        get { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: automaticKey) }
    }

    @ObservationIgnored private(set) var config: UpdateConfig
    private(set) var state = State.idle
    var isConfigured: Bool { config.isConfigured }
    var isBusy: Bool { switch state { case .checking, .downloading: true; default: false } }

    /// What the app is doing now; an update never installs during a recording or a transcription.
    @ObservationIgnored var activity: () -> (recording: Bool, transcribing: Bool) = { (false, false) }
    @ObservationIgnored var quit: () -> Void = { NSApp.terminate(nil) }
    /// What opens an app after the swap; the proof points it at a script that records the call and then opens the app.
    @ObservationIgnored var opener = "/usr/bin/open"
    @ObservationIgnored var confirmSeconds = Core.updateHelper()?.confirmSeconds ?? 60
    /// The proof's stand-in for a person pressing a dialog button; nil in a normal run.
    @ObservationIgnored var onDialog: ((NSAlert) -> Void)?
    @ObservationIgnored private(set) var installer: Process?
    @ObservationIgnored private var stageDir: URL { config.dataDir.appendingPathComponent("updates") }
    /// Written by the new app once it is running; the helper reads it.
    @ObservationIgnored var confirmFile: URL { config.dataDir.appendingPathComponent("update-confirmed") }
    @ObservationIgnored var rollbackFile: URL { config.dataDir.appendingPathComponent("update-rolled-back") }
    @ObservationIgnored private var staged: URL?
    @ObservationIgnored private var stagedRelease: Core.UpdateRelease?
    @ObservationIgnored private var dismissed: String?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var scheduled = false
    @ObservationIgnored private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "Meeting Recorder"]
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    init(config: UpdateConfig) {
        self.config = config
    }

    // MARK: Launch

    /// Called a few seconds after the app started: tells the install helper of the update that launched this copy that this version works.
    func confirmLaunch() {
        guard isConfigured else { return }
        #if UPDATE_PROOF
        if ProcessInfo.processInfo.environment["MR_UPDATE_SKIP_CONFIRM"] != nil { return }
        #endif
        try? FileManager.default.createDirectory(at: config.dataDir, withIntermediateDirectories: true)
        try? Data(config.current.utf8).write(to: confirmFile, options: .atomic)
    }

    /// Says so when the version just before this one was rolled back, and does not offer that version again until the next start or Check for Updates….
    func reportRollbackIfAny() {
        guard let version = (try? String(contentsOf: rollbackFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else { return }
        try? FileManager.default.removeItem(at: rollbackFile)
        dismissed = version
        NSLog("Update to %@ did not launch within %d s and was rolled back.", version, confirmSeconds)
        info(String(localized: "Meeting Recorder \(version) could not start"),
             String(localized: "The update did not open correctly, so Meeting Recorder went back to version \(config.current)."))
    }

    /// Starts checking 15 s after launch and then every day; a round does nothing while checking is off.
    func startSchedule() {
        guard isConfigured, !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            #if UPDATE_PROOF
            let first: Double = ProcessInfo.processInfo.environment["MR_UPDATE_FIRST_CHECK"].flatMap(Double.init) ?? 15
            #else
            let first: Double = 15
            #endif
            try? await Task.sleep(for: .seconds(first))
            while let self {
                await self.checkAutomatically()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func checkAutomatically() async {
        guard isConfigured, Self.automaticChecks, !running else { return }
        await run(byPerson: false)
    }

    /// The menu item and the About button: always answers, with the dialog, an "up to date" note or what went wrong.
    func checkNow() async {
        guard isConfigured, !running else { return }
        dismissed = nil
        await run(byPerson: true)
    }

    // MARK: A round

    private func run(byPerson: Bool) async {
        running = true
        defer { running = false }
        state = .checking
        let release: Core.UpdateRelease?
        switch await fetchNewest() {
        case .failure(let e):
            state = .failed(e.message)
            NSLog("Update check: %@", e.message)
            if byPerson { info(String(localized: "Meeting Recorder could not check for updates"), e.message) }
            return
        case .success(let r): release = r
        }
        guard let release else {
            state = .upToDate
            if byPerson { info(String(localized: "Meeting Recorder is up to date"), String(localized: "You have the newest version, \(config.current).")) }
            return
        }
        if stagedRelease == release, let staged, FileManager.default.fileExists(atPath: staged.path) {
            state = .ready(release)
        } else {
            state = .available(release)
            if case .failure(let e) = await download(release) {
                state = .failed(e.message)
                NSLog("Update download: %@", e.message)
                if byPerson { info(String(localized: "The update could not be downloaded"), e.message) }
                return
            }
        }
        // The dialog is held back while a recording or a transcription is running, and offered at the next round; a person asking is told why.
        if let reason = blocker() {
            if byPerson { info(String(localized: "Meeting Recorder \(release.version) is ready"), reason) }
            return
        }
        guard byPerson || dismissed != release.version else { return }
        await offer(release)
    }

    /// The sentence saying why an update waits, or nil when it may go ahead.
    private func blocker() -> String? {
        let now = activity()
        switch Core.updateInstallBlocker(recording: now.recording, transcribing: now.transcribing) {
        case "recording": return String(localized: "The update is downloaded. It installs when you are not recording, so check again after the recording.")
        case "transcribing": return String(localized: "The update is downloaded. It installs when no transcription is running, so check again after it finishes.")
        default: return nil
        }
    }

    private func offer(_ release: Core.UpdateRelease) async {
        let go = ask(Self.alert(for: release, current: config.current))
        guard go else { dismissed = release.version; return }
        do {
            installer = try await install(release)
            quit()
        } catch let e as UpdateError where e.waiting {
            info(String(localized: "Meeting Recorder \(release.version) is ready"), e.message)
        } catch let e as UpdateError {
            stagedRelease = nil
            state = .failed(e.message)
            info(String(localized: "The update could not be installed"), e.message)
        } catch {}
    }

    /// The dialog: the real app icon, the new version, what changed, and the choice to restart now or later.
    static func alert(for release: Core.UpdateRelease, current: String) -> NSAlert {
        let a = NSAlert()
        // Unset, NSAlert draws the app icon but leaves this property nil, so the icon is set to be shown on purpose.
        a.icon = NSApp.applicationIconImage
        a.messageText = String(localized: "Meeting Recorder \(release.version) is available")
        a.informativeText = String(localized: "You have \(current). It is downloaded and checked.") + (release.notes.map { "\n\n" + $0 } ?? "")
        a.addButton(withTitle: String(localized: "Restart to Update"))
        a.addButton(withTitle: String(localized: "Later"))
        return a
    }

    private func ask(_ alert: NSAlert) -> Bool {
        NSApp.activate()
        onDialog?(alert)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func info(_ title: String, _ text: String) {
        let a = NSAlert()
        a.icon = NSApp.applicationIconImage
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: String(localized: "OK"))
        NSApp.activate()
        onDialog?(a)
        a.runModal()
    }

    // MARK: Network

    private func fetchNewest() async -> Result<Core.UpdateRelease?, UpdateError> {
        guard let feed = config.feed, let key = config.key, let sigURL = Core.updateSignatureURL(feed) else {
            return .failure(UpdateError(Self.message(.notConfigured)))
        }
        do {
            let (data, response) = try await session.data(from: feed)
            if let h = response as? HTTPURLResponse, h.statusCode != 200 { return .failure(UpdateError(String(localized: "The update server answered \(h.statusCode)."))) }
            let (sig, sigResponse) = try await session.data(from: sigURL)
            if let h = sigResponse as? HTTPURLResponse, h.statusCode != 200 { return .failure(UpdateError(Self.message(.badSignature))) }
            switch Core.updateCheck(feed: data, signature: String(decoding: sig, as: UTF8.self), key: key, current: config.current, allowLocal: config.allowLocal) {
            case .upToDate: return .success(nil)
            case .available(let r): return .success(r)
            case .refused(let p): return .failure(UpdateError(Self.message(p)))
            }
        } catch {
            return .failure(UpdateError(String(localized: "The update server could not be reached.")))
        }
    }

    /// Downloads the DMG, checks it against the signed list, opens it, checks the app inside and keeps a copy ready to install.
    private func download(_ release: Core.UpdateRelease) async -> Result<Void, UpdateError> {
        state = .downloading(release)
        let fm = FileManager.default
        func fail(_ message: String) -> Result<Void, UpdateError> {
            try? fm.removeItem(at: stageDir); staged = nil; stagedRelease = nil
            return .failure(UpdateError(message))
        }
        guard let address = URL(string: release.url) else { return fail(Self.message(.invalidEntry)) }
        do {
            try? fm.removeItem(at: stageDir); staged = nil; stagedRelease = nil
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let (tmp, response) = try await session.download(from: address)
            if let h = response as? HTTPURLResponse, h.statusCode != 200 { return fail(String(localized: "The download server answered \(h.statusCode).")) }
            let dmg = stageDir.appendingPathComponent("Meeting Recorder.dmg")
            try fm.moveItem(at: tmp, to: dmg)
            // Hashing a DMG of hundreds of megabytes is file work, so it runs off the main thread.
            let sha = release.sha256
            if let p = await Task.detached(operation: { Core.updateDownloadProblem(dmg, sha256: sha) }).value { return fail(Self.message(p)) }
            let app = try await Self.extractApp(from: dmg, into: stageDir, release: release, config: config)
            try? fm.removeItem(at: dmg)
            staged = app
            stagedRelease = release
            state = .ready(release)
            return .success(())
        } catch let e as UpdateError {
            return fail(e.message)
        } catch {
            return fail(String(localized: "The update could not be downloaded."))
        }
    }

    // MARK: Checking and installing

    /// Opens the DMG read-only, copies the app out and checks it is this app at the version the signed list promised.
    nonisolated private static func extractApp(from dmg: URL, into dir: URL, release: Core.UpdateRelease, config: UpdateConfig) async throws -> URL {
        try await Task.detached {
            let fm = FileManager.default
            let mount = dir.appendingPathComponent("mount")
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) else {
                throw UpdateError(String(localized: "The download could not be opened."))
            }
            defer { _ = run("/usr/bin/hdiutil", ["detach", "-force", mount.path]); try? fm.removeItem(at: mount) }
            let source = mount.appendingPathComponent("Meeting Recorder.app")
            let out = dir.appendingPathComponent("Meeting Recorder.app")
            guard fm.fileExists(atPath: source.path), run("/usr/bin/ditto", [source.path, out.path]) else { throw UpdateError(String(localized: "The download has no Meeting Recorder app.")) }
            if let why = appProblem(out, release: release, config: config) { throw UpdateError(why) }
            return out
        }.value
    }

    /// nil when the app is this app, at exactly the promised version, newer than the running one, with an intact code signature.
    nonisolated private static func appProblem(_ app: URL, release: Core.UpdateRelease, config: UpdateConfig) -> String? {
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        if let p = Core.updateAppProblem(foundBundleID: plist?["CFBundleIdentifier"] as? String ?? "", wantBundleID: config.bundleID,
                                         foundVersion: plist?["CFBundleShortVersionString"] as? String ?? "", releaseVersion: release.version, current: config.current) {
            return message(p)
        }
        switch CodeSigning.problem(with: app) {
        case nil: return nil
        case "other developer": return String(localized: "The new app is not signed by the same developer as this one.")
        default: return String(localized: "The new app's signature is not valid.")
        }
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Puts the checked app next to the running one, then starts the helper that swaps them once this process has quit.
    /// The copy happens first so a folder this app cannot write to is reported while the person can still read it.
    private func install(_ release: Core.UpdateRelease) async throws -> Process {
        guard let staged, case .ready = state, let helper = Core.updateHelper() else { throw UpdateError(String(localized: "There is no downloaded update to install.")) }
        let parent = config.target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError(String(localized: "Meeting Recorder cannot change \(parent.path). Download the DMG from the website and drag Meeting Recorder over the old one."))
        }
        let incoming = parent.appendingPathComponent(".Meeting-Recorder-incoming.app")
        let config = self.config
        // The copy and the signature check are file work; they run off the main thread.
        try await Task.detached {
            try? FileManager.default.removeItem(at: incoming)
            guard Self.run("/usr/bin/ditto", [staged.path, incoming.path]) else { throw UpdateError(String(localized: "The update could not be copied next to Meeting Recorder.")) }
            // The staged copy sat in the data folder since the download, so it is checked again where it will run from.
            if let why = Self.appProblem(incoming, release: release, config: config) {
                try? FileManager.default.removeItem(at: incoming)
                throw UpdateError(why)
            }
        }.value
        // Checked again here, after the dialog and the copy: a recording may have started in the meantime.
        if let reason = blocker() {
            try? FileManager.default.removeItem(at: incoming)
            throw UpdateError(reason, waiting: true)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", helper.script, "sh", String(getpid()), config.target.path, incoming.path, "1", stageDir.path, opener, confirmFile.path, release.version, String(confirmSeconds), rollbackFile.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw UpdateError(String(localized: "The update could not be started."))
        }
        return p
    }

    // MARK: Words

    nonisolated static func message(_ problem: Core.UpdateProblem) -> String {
        switch problem {
        case .notConfigured: String(localized: "This copy was built from source and has no update address.")
        case .tooLarge, .unreadable: String(localized: "The update list could not be read.")
        case .badSignature: String(localized: "The update list is not signed by Meeting Recorder's key.")
        case .invalidEntry: String(localized: "The update list has an entry that is not valid.")
        case .preRelease: String(localized: "The update list offers a pre-release, which is never installed.")
        case .wrongApp: String(localized: "The download is not Meeting Recorder.")
        case .wrongVersion: String(localized: "The download is not the version the update list named.")
        case .hashMismatch: String(localized: "The download does not match the signed update list, so it was thrown away.")
        }
    }

    /// One line for the Updates pane in Settings: what the last check found.
    var statusLine: String {
        switch state {
        case .idle: String(localized: "Not checked yet.")
        case .checking: String(localized: "Checking…")
        case .upToDate: String(localized: "Meeting Recorder is up to date.")
        case .available(let r): String(localized: "Version \(r.version) is available.")
        case .downloading(let r): String(localized: "Downloading version \(r.version)…")
        case .ready(let r): String(localized: "Version \(r.version) is downloaded and ready.")
        case .failed(let m): m
        }
    }
}
