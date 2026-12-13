import AVFoundation
import CoreAudio
import AppKit
import Foundation
import Observation

enum Phase: Equatable { case idle, recording, paused, saving }

/// Why a command could not run; shown in the app and thrown to Shortcuts.
enum RecorderError: LocalizedError {
    case noInput, alreadyRecording, notRecording, busy
    case cannotStart(String)

    var errorDescription: String? {
        switch self {
        case .noInput: String(localized: "No input is available to record. Allow microphone access or connect a microphone.")
        case .alreadyRecording: String(localized: "A recording is already in progress.")
        case .notRecording: String(localized: "There is no recording in progress.")
        case .busy: String(localized: "The last meeting is still being saved.")
        case .cannotStart(let why): String(localized: "The recording could not be started: \(why).")
        }
    }
}

/// Owns the inputs, the recording session and everything the views show.
@MainActor @Observable
final class RecorderController {
    static let shared = RecorderController()

    // Ready view
    var title = ""
    // The ready view keeps its choices between launches, as the original does.
    var format: Core.Format = .mono { didSet { Self.defaults.set(format.rawValue, forKey: "format") } }
    var language = "auto" { didSet { Self.defaults.set(language, forKey: "language") } }
    private(set) var computerAudioOn = true
    private static let defaults = UserDefaults.standard
    private(set) var microphones: [Core.Microphone] = []
    /// The microphones that will be recorded: the user's choice where it is present, else the default one.
    private(set) var chosenMics: Set<String> = []
    /// What the user ticked; nil until they choose. Kept apart from `chosenMics` so a microphone that is
    /// unplugged and plugged in again is still ticked, and an empty list means computer audio only.
    private var micChoice: [String]? { didSet { Self.defaults.set(micChoice, forKey: "mics") } }
    private(set) var phase: Phase = .idle

    // Live state
    private(set) var elapsed = 0
    private(set) var waves: [String: [Double]] = [:]
    private var waveRings: [String: Core.Wave] = [:]
    private(set) var inputNames: [(id: String, name: String)] = []
    private(set) var computerAudioSilent = false
    private(set) var computerAudioFailure: String?
    /// Chosen microphones that have delivered only digital silence for 8 s: a headset in the wrong profile, or a muted or broken input.
    private(set) var silentMics: [String] = []
    private(set) var micPermission: AVAuthorizationStatus = .notDetermined
    var errorMessage: String?
    private(set) var lastSaved: URL?
    private(set) var orphans: [Core.SessionRecord] = []

    var onboardingDone: Bool {
        get { UserDefaults.standard.bool(forKey: "onboardingDone") }
        set { UserDefaults.standard.set(newValue, forKey: "onboardingDone") }
    }
    var compactVisible = false { didSet { CompactPanelController.shared.setVisible(compactVisible, controller: self) } }

    private var mics: [MicCapture] = []
    private var tap: SystemAudioTap?
    private var sinks: [TrackSink] = []
    private var session: Core.SessionRecord?
    private let sessionsRoot: URL
    private var startUptime = 0.0
    private var pausedTotal = 0.0
    private var pausedAt: Double?
    private var uiTimer: Timer?
    private var fillTimer: DispatchSourceTimer?
    private var monitoring = false
    /// True while the ready view is on screen: it wants live waves even when nothing records.
    var readyVisible = false
    /// Called once a save ends, for a quit that waited for it.
    var onSaveFinished: (() -> Void)?
    /// Set by the menu bar item, which lives as long as the app; opens the main window.
    var openMainWindow: (() -> Void)?
    private var stopObserving: (() -> Void)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        sessionsRoot = support.appendingPathComponent("Meeting Recorder/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionsRoot, withIntermediateDirectories: true)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        if let raw = Self.defaults.string(forKey: "format"), let saved = Core.Format(rawValue: raw) { format = saved }
        language = Self.defaults.string(forKey: "language") ?? "auto"
        micChoice = Self.defaults.stringArray(forKey: "mics")
        computerAudioOn = Self.defaults.object(forKey: "computerAudio") as? Bool ?? true
        refreshDevices()
        refreshOrphans()
    }

    static var meetingsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Meetings", isDirectory: true)
    }

    var isRecording: Bool { phase == .recording || phase == .paused }
    var clock: String { Core.formatElapsed(elapsed) }

    // MARK: Devices and monitoring

    func refreshDevices() {
        microphones = AudioDevices.microphones()
        chosenMics = Set(Core.pickMics(present: microphones, defaultID: AudioDevices.defaultInputUID(), chosen: micChoice))
    }

    /// The original keeps the last ticked input on, so a recording always has something to record.
    func setComputerAudio(_ on: Bool) {
        guard on || !chosenMics.isEmpty else { return }
        computerAudioOn = on
        Self.defaults.set(on, forKey: "computerAudio")
        restartMonitoring()
    }

    func setMic(_ id: String, on: Bool) {
        guard on || computerAudioOn || chosenMics.count > 1 || !chosenMics.contains(id) else { return }
        var choice = micChoice ?? Array(chosenMics)
        choice.removeAll { $0 == id }
        if on { choice.append(id) }
        micChoice = choice
        refreshDevices()
        restartMonitoring()
    }

    /// Lets go of the microphones and the tap when nothing needs them, so the orange dot goes away.
    func releaseInputsIfIdle() {
        guard !readyVisible, !isRecording else { return }
        stopMonitoring()
    }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        refreshDevices()
        restartMonitoring()
    }

    /// Re-reads the microphone access and, when it changed while idle, restarts the inputs so a newly allowed one is captured.
    func refreshMicrophonePermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status != micPermission else { return }
        micPermission = status
        if monitoring { restartMonitoring() }
    }

    /// Starts the inputs so the waves move before recording; nothing is written.
    func startMonitoring() {
        guard !monitoring, !isRecording else { return }
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        monitoring = true
        refreshDevices()
        var sinks: [TrackSink] = []
        if micPermission == .authorized {
            for mic in microphones where chosenMics.contains(mic.id) {
                let capture = MicCapture(microphone: mic)
                capture.start()
                mics.append(capture); sinks.append(capture.sink)
            }
        }
        if onboardingDone && computerAudioOn {
            let tap = SystemAudioTap()
            tap.start()
            self.tap = tap; sinks.append(tap.sink)
        }
        self.sinks = sinks
        inputNames = sinks.map { ($0.id, $0.name) }
        waveRings = Dictionary(uniqueKeysWithValues: sinks.map { ($0.id, Core.Wave()) })
        waves = Dictionary(uniqueKeysWithValues: sinks.map { ($0.id, [Double](repeating: 0, count: Core.Wave.capacity)) })
        startTimers()
        stopObserving = AudioDevices.observe([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]) { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
    }

    func stopMonitoring() {
        guard monitoring, !isRecording else { return }
        monitoring = false
        mics.forEach { $0.stop() }; mics = []
        tap?.stop(); tap = nil
        // Without a tap there is nothing to be silent or to have failed; the last values would keep a hint on screen.
        computerAudioSilent = false; computerAudioFailure = nil; silentMics = []
        sinks = []; inputNames = []; waves = [:]; waveRings = [:]
        stopTimers()
        stopObserving?(); stopObserving = nil
    }

    func restartMonitoring() {
        guard !isRecording else { return }
        stopMonitoring(); startMonitoring()
    }

    private func devicesChanged() {
        if isRecording {
            // A recording keeps its inputs; a dropped device is filled with silence and retried.
            microphones = AudioDevices.microphones()
        } else {
            let previous = Set(microphones.map(\.id))
            refreshDevices()
            if Set(microphones.map(\.id)) != previous { restartMonitoring() }
        }
    }

    // MARK: Timers

    private func startTimers() {
        stopTimers()
        uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.uiTick() }
        }
        let timer = Self.makeFillTimer(sinks: sinks, mics: mics, tap: tap)
        fillTimer = timer
    }

    /// Built outside the main actor: the handler runs on a background queue, and a
    /// closure made inside a main-actor method would be main-actor isolated and trap there.
    private nonisolated static func makeFillTimer(sinks: [TrackSink], mics: [MicCapture], tap: SystemAudioTap?) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        nonisolated(unsafe) var count = 0
        timer.setEventHandler {
            sinks.forEach { $0.track.tick() }
            count += 1
            tap?.restartIfRateChanged()
            if count % 10 == 0 { mics.forEach { $0.restartIfNeeded() } }
        }
        timer.resume()
        return timer
    }

    private func stopTimers() {
        uiTimer?.invalidate(); uiTimer = nil
        fillTimer?.cancel(); fillTimer = nil
    }

    private func uiTick() {
        for sink in sinks {
            let peak = sink.track.takePeak()
            // Waves freeze while paused.
            if phase != .paused, let ring = waveRings[sink.id] {
                ring.push(Core.meterLevel(peak: peak))
                waves[sink.id] = ring.values
            }
        }
        if isRecording {
            let now = Core.now
            let paused = pausedAt.map { now - $0 } ?? 0
            elapsed = Int(now - startUptime - pausedTotal - paused)
        }
        let silent = mics.filter { $0.sink.track.silent(for: 8) }.map(\.sink.name)
        if silent != silentMics { silentMics = silent }
        if let tap {
            computerAudioSilent = tap.sink.track.silent(for: 8)
            computerAudioFailure = tap.failure
        }
    }

    // MARK: Recording

    /// The interface's commands show a failure in the app; Shortcuts calls the throwing versions.
    private func report(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    func start(named name: String? = nil) { report { try startRecording(named: name) } }
    func togglePause() { report { try pauseOrResume() } }
    func stop() { report { try stopRecording() } }

    func startRecording(named name: String? = nil) throws {
        guard phase == .idle else { throw isRecording ? RecorderError.alreadyRecording : RecorderError.busy }
        if !monitoring { startMonitoring() }
        let chosen = sinks
        guard !chosen.isEmpty else { releaseInputsIfIdle(); throw RecorderError.noInput }
        if let name, !name.isEmpty { title = name }
        let finalTitle = title.trimmingCharacters(in: .whitespaces).isEmpty
            ? String(localized: "Meeting \(Date.now.formatted(date: .omitted, time: .shortened))")
            : title
        let record = Core.SessionRecord(
            id: UUID().uuidString, title: finalTitle, startedAt: Int(Date.now.timeIntervalSince1970), format: format, language: language,
            tracks: chosen.map { Core.TrackInfo(kind: $0.kind, file: "\($0.kind == .computer ? "computer" : "mic-\(micNumber($0))").raw", deviceName: $0.name) },
            pid: ProcessInfo.processInfo.processIdentifier, youName: Profile.yourName)
        guard let dir = Core.createSession(root: sessionsRoot, record: record) else {
            releaseInputsIfIdle()
            throw RecorderError.cannotStart(String(localized: "its folder could not be created"))
        }
        for (sink, info) in zip(chosen, record.tracks) where !sink.track.begin(file: dir.appendingPathComponent(info.file)) {
            chosen.forEach { $0.track.end() }
            Core.removeSession(root: sessionsRoot, id: record.id)
            releaseInputsIfIdle()
            throw RecorderError.cannotStart(String(localized: "its file could not be created"))
        }
        session = record
        startUptime = Core.now; pausedTotal = 0; pausedAt = nil; elapsed = 0
        phase = .recording
        lastSaved = nil
    }

    private func micNumber(_ sink: TrackSink) -> Int {
        (sinks.filter { $0.kind == .mic }.firstIndex { $0 === sink } ?? 0) + 1
    }

    func pauseOrResume() throws {
        switch phase {
        case .recording:
            pausedAt = Core.now; phase = .paused
            sinks.forEach { $0.track.setPaused(true) }
        case .paused:
            if let pausedAt { pausedTotal += Core.now - pausedAt }
            pausedAt = nil; phase = .recording
            sinks.forEach { $0.track.setPaused(false) }
        default: throw RecorderError.notRecording
        }
    }

    func stopRecording() throws {
        guard isRecording, let record = session else { throw RecorderError.notRecording }
        phase = .saving
        sinks.forEach { $0.track.end() }
        session = nil
        releaseInputsIfIdle()
        Task { await save(record, clearTitle: true) }
    }

    private func save(_ record: Core.SessionRecord, clearTitle: Bool) async {
        let dir = sessionsRoot.appendingPathComponent(record.id, isDirectory: true)
        let root = Self.meetingsRoot
        do {
            let folder = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                return try Core.export(record: record, sessionDirectory: dir, meetingsRoot: root)
            }.value
            Core.removeSession(root: sessionsRoot, id: record.id)
            lastSaved = folder
            if clearTitle { title = "" }
        } catch Core.ExportFailure.nothingRecorded {
            Core.removeSession(root: sessionsRoot, id: record.id)
            errorMessage = String(localized: "Nothing was recorded.")
        } catch {
            // The raw tracks stay, so the next launch offers to save them again.
            errorMessage = String(localized: "The meeting could not be saved: \(error.localizedDescription). The recording is kept and can be saved on the next launch.")
        }
        if phase == .saving { phase = .idle }
        onSaveFinished?(); onSaveFinished = nil
    }

    func discard() {
        guard isRecording, let record = session else { return }
        sinks.forEach { $0.track.end() }
        session = nil
        Core.removeSession(root: sessionsRoot, id: record.id)
        phase = .idle; elapsed = 0
        releaseInputsIfIdle()
    }

    /// Opens the main window from anywhere (the compact panel, the menu bar).
    func showMainWindow() {
        NSApp.activate()
        openMainWindow?()
    }

    // MARK: Crash recovery

    private func refreshOrphans() {
        orphans = Core.orphans(root: sessionsRoot)
    }

    func duration(of record: Core.SessionRecord) -> Int { Core.duration(root: sessionsRoot, of: record) }

    /// Saves a recovered session. It waits while a recording or another save is running, because they
    /// share the phase and the title.
    func saveOrphan(_ record: Core.SessionRecord) {
        guard phase == .idle else { return }
        orphans.removeAll { $0.id == record.id }
        phase = .saving
        Task { await save(record, clearTitle: false) }
    }
    func discardOrphan(_ record: Core.SessionRecord) {
        Core.removeSession(root: sessionsRoot, id: record.id)
        Core.discardExport(meetingsRoot: Self.meetingsRoot, id: record.id)
        orphans.removeAll { $0.id == record.id }
    }
    func postponeOrphan(_ record: Core.SessionRecord) { orphans.removeAll { $0.id == record.id } }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
