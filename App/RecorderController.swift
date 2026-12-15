import AVFoundation
import AudioEncoder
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

    /// The name of the recording being made; the recording view edits it, and it is empty between recordings.
    var title = ""
    // The choices are kept between launches, as the original does.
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

    // Webcam
    /// The camera toggle, remembered between launches.
    private(set) var webcamOn = false
    /// The camera the user picked; kept when it is unplugged so it comes back when plugged in again.
    private var cameraChoice = "" { didSet { Self.defaults.set(cameraChoice, forKey: "webcamCamera") } }
    private(set) var cameras: [Core.Camera] = []
    /// The camera that is recorded: the picked one when present, else the first real camera.
    private(set) var cameraPick: String?
    private(set) var cameraPermission: AVAuthorizationStatus = .notDetermined
    /// True while the camera session runs, for the live preview.
    private(set) var cameraShowing = false
    private(set) var cameraFailure: String?
    let camera = WebcamCapture()
    private var cameraInUse: String?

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
    private var sessionDirectory: URL?
    /// A recording or resume with the camera on starts its audio once the camera's first frame is in.
    private var audioPending = false
    private var resuming = false
    private var pendingStart: Task<Void, Never>?
    private var partNumber = 0
    private var currentPart: String?
    /// Parts being closed in the background; a save waits for them.
    private var closingParts: [Task<Void, Never>] = []
    private let sessionsRoot: URL
    private var startUptime = 0.0
    private var pausedTotal = 0.0
    private var pausedAt: Double?
    private var uiTimer: Timer?
    private var fillTimer: DispatchSourceTimer?
    private var monitoring = false
    /// Called once a save ends, for a quit that waited for it.
    var onSaveFinished: (() -> Void)?
    /// Set by the menu bar item, which lives as long as the app; opens the main window.
    var openMainWindow: (() -> Void)?
    /// Watches the audio devices for the life of the app, so the Record menu lists a microphone as soon as it is plugged in.
    private var stopObserving: (() -> Void)?

    init() {
        let support = AppPaths.applicationSupport
        sessionsRoot = support.appendingPathComponent("Meeting Recorder/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionsRoot, withIntermediateDirectories: true)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        if let raw = Self.defaults.string(forKey: "format"), let saved = Core.Format(rawValue: raw) { format = saved }
        language = Self.defaults.string(forKey: "language") ?? "auto"
        micChoice = Self.defaults.stringArray(forKey: "mics")
        computerAudioOn = Self.defaults.object(forKey: "computerAudio") as? Bool ?? true
        webcamOn = Self.defaults.bool(forKey: "webcam")
        cameraChoice = Self.defaults.string(forKey: "webcamCamera") ?? ""
        cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.camerasChanged() }
            }
        }
        refreshCameras()
        refreshDevices()
        refreshOrphans()
        stopObserving = AudioDevices.observe([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]) { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
    }

    static var meetingsRoot: URL {
        AppPaths.meetingsRoot
    }

    var isRecording: Bool { phase == .recording || phase == .paused }
    var clock: String { Core.formatElapsed(elapsed) }

    // MARK: Devices and monitoring

    func refreshDevices() {
        #if DEMO_MODE
        microphones = DemoMode.microphones
        chosenMics = Set(microphones.map(\.id))
        #else
        microphones = AudioDevices.microphones()
        chosenMics = Set(Core.pickMics(present: microphones, defaultID: AudioDevices.defaultInputUID(), chosen: micChoice))
        #endif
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
        guard !isRecording else { return }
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
        #if DEMO_MODE
        return
        #else
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        if camera != cameraPermission { cameraPermission = camera; syncCamera() }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status != micPermission else { return }
        micPermission = status
        if monitoring { restartMonitoring() }
        #endif
    }

    // MARK: Webcam

    private var cameraWanted: Bool { webcamOn && cameraPermission == .authorized && cameraPick != nil }

    var selectedCamera: String {
        get { cameraPick ?? "" }
        set {
            guard !isRecording else { return }
            cameraChoice = newValue
            refreshCameras()
            syncCamera()
        }
    }

    private func refreshCameras() {
        #if DEMO_MODE
        cameras = []
        cameraPick = nil
        #else
        let found = Core.chooseCamera(from: WebcamCapture.cameras(), saved: cameraChoice)
        cameras = found.cameras
        cameraPick = found.pick
        #endif
    }

    private func camerasChanged() {
        refreshCameras()
        if !isRecording { syncCamera() }
    }

    /// Runs the camera session while it is wanted and something shows or records it; lets go of the camera otherwise, so its light goes out.
    private func syncCamera() {
        let run = cameraWanted && (monitoring || isRecording)
        if run, let pick = cameraPick {
            if cameraInUse != pick {
                cameraFailure = camera.use(cameraID: pick) ? nil : String(localized: "This camera could not be opened. Another app may be using it.")
                cameraInUse = cameraFailure == nil ? pick : nil
            }
            if cameraInUse != nil { camera.start() }
        } else {
            camera.stop()
        }
        cameraShowing = run && cameraInUse != nil
    }

    func setWebcam(_ on: Bool) {
        if on, cameraPermission == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
                applyWebcam(true)
            }
            return
        }
        applyWebcam(on)
    }

    func requestCamera() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
            syncCamera()
        }
    }

    /// Turning the camera off or on during a recording ends or starts a part; the time off is filled with black.
    private func applyWebcam(_ on: Bool) {
        webcamOn = on
        Self.defaults.set(on, forKey: "webcam")
        refreshCameras()
        if isRecording {
            if on {
                syncCamera()
                if phase == .recording { startPart() }
            } else {
                // Before the audio has begun there is nothing to place the picture against.
                if audioPending { camera.cancelPart(); currentPart = nil } else { endPart() }
                syncCamera()
            }
        } else {
            syncCamera()
        }
    }

    private func startPart() {
        guard let dir = sessionDirectory, cameraWanted, currentPart == nil else { return }
        let file = String(format: "webcam-%03d.mp4", partNumber)
        do {
            try camera.beginPart(file: dir.appendingPathComponent(file))
            currentPart = file
            partNumber += 1
        } catch {
            cameraFailure = String(localized: "The camera could not be recorded: \(error.localizedDescription)")
        }
    }

    /// Closes the running part and lists it with where it sits on the audio's clock: the recorded time without the pauses.
    private func endPart() {
        guard let dir = sessionDirectory, let file = currentPart else { return }
        currentPart = nil
        let (began, skipped) = (startUptime, pausedTotal)
        closingParts.append(Task {
            guard let part = await camera.endPart() else { return }
            let start = max(0, part.first - began - skipped)
            Core.addWebcamPart(sessionDirectory: dir, file: file, start: start, end: start + part.length)
        })
    }

    /// Starts the inputs so the waves move before recording; nothing is written.
    func startMonitoring() {
        guard !monitoring, !isRecording else { return }
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        #if DEMO_MODE
        micPermission = .authorized
        #endif
        monitoring = true
        refreshDevices()
        var sinks: [TrackSink] = []
        #if DEMO_MODE
        sinks = DemoMode.feed.sinks
        #else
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
        #endif
        self.sinks = sinks
        inputNames = sinks.map { ($0.id, $0.name) }
        waveRings = Dictionary(uniqueKeysWithValues: sinks.map { ($0.id, Core.Wave()) })
        waves = Dictionary(uniqueKeysWithValues: sinks.map { ($0.id, [Double](repeating: 0, count: Core.Wave.capacity)) })
        startTimers()
        refreshCameras()
        syncCamera()
    }

    func stopMonitoring() {
        guard monitoring, !isRecording else { return }
        monitoring = false
        stopAudioInputs()
        // Without a tap there is nothing to be silent or to have failed; the last values would keep a hint on screen.
        computerAudioSilent = false; computerAudioFailure = nil; silentMics = []
        sinks = []; inputNames = []; waves = [:]; waveRings = [:]
        stopTimers()
        syncCamera()
    }

    /// Each input hands its track the frames its converter still held back as it stops.
    private func stopAudioInputs() {
        mics.forEach { $0.stop() }; mics = []
        tap?.stop(); tap = nil
    }

    /// Only restarts inputs that are already running: with nothing on screen needing live waves, a changed choice waits for the next recording.
    func restartMonitoring() {
        guard !isRecording, monitoring else { return }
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
        if isRecording && !audioPending {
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
        title = name ?? ""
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
        session = record
        sessionDirectory = dir
        partNumber = 0; currentPart = nil; closingParts = []
        NotesStore.shared.keepCopy(in: dir)
        lastSaved = nil
        elapsed = 0; pausedTotal = 0; pausedAt = nil
        phase = .recording
        guard cameraWanted else { return try beginAudio() }
        syncCamera()
        startPart()
        // With the camera already running its first frame is moments away; a cold camera is waited for.
        if Core.now - camera.newestFrame < 1 { return try beginAudio() }
        audioPending = true
        pendingStart = Task {
            _ = await camera.firstFrame(limit: 3)
            guard audioPending else { return }
            audioPending = false
            do { try beginAudio() } catch {
                errorMessage = error.localizedDescription
                discard()
            }
        }
    }

    /// Starts writing the tracks; the audio's clock begins here.
    private func beginAudio() throws {
        guard let record = session, let dir = sessionDirectory else { return }
        for (sink, info) in zip(sinks, record.tracks) where !sink.track.begin(file: dir.appendingPathComponent(info.file)) {
            sinks.forEach { $0.track.end() }
            Core.removeSession(root: sessionsRoot, id: record.id)
            camera.cancelPart()
            session = nil; sessionDirectory = nil; phase = .idle
            releaseInputsIfIdle()
            throw RecorderError.cannotStart(String(localized: "its file could not be created"))
        }
        startUptime = Core.now
        #if DEMO_MODE
        DemoMode.feed.begin()
        #endif
    }

    private func micNumber(_ sink: TrackSink) -> Int {
        (sinks.filter { $0.kind == .mic }.firstIndex { $0 === sink } ?? 0) + 1
    }

    func pauseOrResume() throws {
        switch phase {
        case .recording:
            guard !audioPending else { return }
            pausedAt = Core.now; phase = .paused
            sinks.forEach { $0.track.setPaused(true) }
            // A pause ends the picture's part where the audio stops.
            endPart()
        case .paused:
            guard !resuming else { return }
            guard cameraWanted else { return finishResume() }
            // The camera comes back first, so the audio can wait for its first frame.
            startPart()
            resuming = true
            pendingStart = Task {
                _ = await camera.firstFrame(limit: 3)
                resuming = false
                finishResume()
            }
        default: throw RecorderError.notRecording
        }
    }

    private func finishResume() {
        guard phase == .paused else { return }
        if let pausedAt { pausedTotal += Core.now - pausedAt }
        pausedAt = nil; phase = .recording
        sinks.forEach { $0.track.setPaused(false) }
    }

    func stopRecording() throws {
        guard isRecording, var record = session else { throw RecorderError.notRecording }
        if audioPending { discard(); return }
        // The recording view lets the name be edited while recording; the session on disk keeps the name it started with.
        let edited = title.trimmingCharacters(in: .whitespaces)
        if !edited.isEmpty { record.title = edited }
        pendingStart?.cancel(); resuming = false
        phase = .saving
        #if DEMO_MODE
        DemoMode.feed.stop()
        #endif
        // The inputs stop before the tracks end, so the frames their converters still held back reach the files. The fill
        // timer stops first, because it restarts a microphone it finds stopped.
        stopTimers()
        stopAudioInputs()
        sinks.forEach { $0.track.end() }
        session = nil
        if let dir = sessionDirectory { NotesStore.shared.keepCopy(in: dir) }
        endPart()
        sessionDirectory = nil
        let closing = closingParts
        closingParts = []
        releaseInputsIfIdle()
        Task {
            for part in closing { await part.value }
            await save(record, clearTitle: true)
        }
    }

    private func save(_ record: Core.SessionRecord, clearTitle: Bool) async {
        let dir = sessionsRoot.appendingPathComponent(record.id, isDirectory: true)
        let root = Self.meetingsRoot
        do {
            let folder = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                return try await Core.export(record: record, sessionDirectory: dir, meetingsRoot: root)
            }.value
            Core.removeSession(root: sessionsRoot, id: record.id)
            lastSaved = folder
            // As the original does, the transcript is made as soon as the meeting is saved.
            TranscriptionService.shared.transcribe(folder: folder, language: record.language)
        } catch Core.ExportFailure.nothingRecorded {
            Core.removeSession(root: sessionsRoot, id: record.id)
            errorMessage = String(localized: "Nothing was recorded.")
        } catch {
            // The raw tracks stay, so the next launch offers to save them again.
            errorMessage = String(localized: "The meeting could not be saved: \(error.localizedDescription). The recording is kept and can be saved on the next launch.")
        }
        if clearTitle { title = "" }
        if phase == .saving { phase = .idle }
        onSaveFinished?(); onSaveFinished = nil
    }

    func discard() {
        guard isRecording, let record = session else { return }
        pendingStart?.cancel(); audioPending = false; resuming = false
        sinks.forEach { $0.track.end() }
        camera.cancelPart()
        currentPart = nil; sessionDirectory = nil; closingParts = []
        session = nil
        Core.removeSession(root: sessionsRoot, id: record.id)
        phase = .idle; elapsed = 0; title = ""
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
