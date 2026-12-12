import AVFoundation
import CoreAudio
import AppKit
import Foundation
import Observation

enum Phase: Equatable { case idle, recording, paused, saving }

/// Owns the inputs, the recording session and everything the views show.
@MainActor @Observable
final class RecorderController {
    static let shared = RecorderController()

    // Ready view
    var title = ""
    var format: Core.Format = .mono
    var language = "auto"
    private(set) var microphones: [Core.Microphone] = []
    var chosenMics: Set<String> = []
    private(set) var phase: Phase = .idle

    // Live state
    private(set) var elapsed = 0
    private(set) var waves: [String: [Double]] = [:]
    private var waveRings: [String: Core.Wave] = [:]
    private(set) var inputNames: [(id: String, name: String)] = []
    private(set) var computerAudioSilent = false
    private(set) var computerAudioFailure: String?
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
    private var stopObserving: (() -> Void)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        sessionsRoot = support.appendingPathComponent("Meeting Recorder/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionsRoot, withIntermediateDirectories: true)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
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
        let chosen = Core.pickMics(present: microphones, defaultID: AudioDevices.defaultInputUID(), chosen: chosenMics.isEmpty ? nil : Array(chosenMics))
        chosenMics = Set(chosen)
    }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        refreshDevices()
        restartMonitoring()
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
        if onboardingDone {
            let tap = SystemAudioTap()
            tap.start()
            self.tap = tap; sinks.append(tap.sink)
            computerAudioFailure = tap.failure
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
        let timer = Self.makeFillTimer(sinks: sinks, mics: mics)
        fillTimer = timer
    }

    /// Built outside the main actor: the handler runs on a background queue, and a
    /// closure made inside a main-actor method would be main-actor isolated and trap there.
    private nonisolated static func makeFillTimer(sinks: [TrackSink], mics: [MicCapture]) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        nonisolated(unsafe) var count = 0
        timer.setEventHandler {
            sinks.forEach { $0.track.tick() }
            count += 1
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
        if let tap { computerAudioSilent = tap.sink.track.silent(for: 8) }
    }

    // MARK: Recording

    func start(named name: String? = nil) {
        guard phase == .idle else { return }
        if let name, !name.isEmpty { title = name }
        if !monitoring { startMonitoring() }
        let chosen = sinks
        guard !chosen.isEmpty else { errorMessage = String(localized: "No input is available to record. Allow microphone access or connect a microphone."); return }
        let finalTitle = title.trimmingCharacters(in: .whitespaces).isEmpty
            ? String(localized: "Meeting \(Date.now.formatted(date: .omitted, time: .shortened))")
            : title
        let record = Core.SessionRecord(
            id: UUID().uuidString, title: finalTitle, startedAt: Int(Date.now.timeIntervalSince1970), format: format, language: language,
            tracks: chosen.map { Core.TrackInfo(kind: $0.kind, file: "\($0.kind == .computer ? "computer" : "mic-\(micNumber($0))").raw", deviceName: $0.name) },
            pid: ProcessInfo.processInfo.processIdentifier)
        guard let dir = Core.createSession(root: sessionsRoot, record: record) else {
            errorMessage = String(localized: "The recording could not be started: its folder could not be created.")
            return
        }
        for (sink, info) in zip(chosen, record.tracks) where !sink.track.begin(file: dir.appendingPathComponent(info.file)) {
            chosen.forEach { $0.track.end() }
            Core.removeSession(root: sessionsRoot, id: record.id)
            errorMessage = String(localized: "The recording could not be started: its file could not be created.")
            return
        }
        session = record
        startUptime = Core.now; pausedTotal = 0; pausedAt = nil; elapsed = 0
        phase = .recording
        lastSaved = nil
    }

    private func micNumber(_ sink: TrackSink) -> Int {
        (sinks.filter { $0.kind == .mic }.firstIndex { $0 === sink } ?? 0) + 1
    }

    func togglePause() {
        switch phase {
        case .recording:
            pausedAt = Core.now; phase = .paused
            sinks.forEach { $0.track.setPaused(true) }
        case .paused:
            if let pausedAt { pausedTotal += Core.now - pausedAt }
            pausedAt = nil; phase = .recording
            sinks.forEach { $0.track.setPaused(false) }
        default: break
        }
    }

    func stop() {
        guard isRecording, let record = session else { return }
        phase = .saving
        sinks.forEach { $0.track.end() }
        session = nil
        Task { await save(record) }
    }

    private func save(_ record: Core.SessionRecord) async {
        let dir = sessionsRoot.appendingPathComponent(record.id, isDirectory: true)
        let root = Self.meetingsRoot
        do {
            let folder = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                return try Core.export(record: record, sessionDirectory: dir, meetingsRoot: root)
            }.value
            Core.removeSession(root: sessionsRoot, id: record.id)
            lastSaved = folder
            title = ""
        } catch Core.ExportFailure.nothingRecorded {
            Core.removeSession(root: sessionsRoot, id: record.id)
            errorMessage = String(localized: "Nothing was recorded.")
        } catch {
            // The raw tracks stay, so the next launch offers to save them again.
            errorMessage = String(localized: "The meeting could not be saved: \(error.localizedDescription). The recording is kept and can be saved on the next launch.")
        }
        if phase == .saving { phase = .idle }
    }

    func discard() {
        guard isRecording, let record = session else { return }
        sinks.forEach { $0.track.end() }
        session = nil
        Core.removeSession(root: sessionsRoot, id: record.id)
        phase = .idle; elapsed = 0
    }

    // MARK: Crash recovery

    private func refreshOrphans() {
        orphans = Core.orphans(root: sessionsRoot)
    }

    func duration(of record: Core.SessionRecord) -> Int { Core.duration(root: sessionsRoot, of: record) }

    func saveOrphan(_ record: Core.SessionRecord) {
        orphans.removeAll { $0.id == record.id }
        Task { await save(record) }
    }
    func discardOrphan(_ record: Core.SessionRecord) { Core.removeSession(root: sessionsRoot, id: record.id); orphans.removeAll { $0.id == record.id } }
    func postponeOrphan(_ record: Core.SessionRecord) { orphans.removeAll { $0.id == record.id } }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
