import AVFoundation
import CoreAudio
import AppKit
import Foundation
import MeetingKit
import Observation

enum Phase: Equatable { case idle, recording, paused, saving }

/// Owns the inputs, the recording session and everything the views show.
@MainActor @Observable
final class RecorderController {
    static let shared = RecorderController()

    // Ready view
    var title = ""
    var format: Format = .mono
    var language = "auto"
    private(set) var microphones: [Microphone] = []
    var chosenMics: Set<String> = []
    private(set) var phase: Phase = .idle

    // Live state
    private(set) var elapsed = 0
    private(set) var waves: [String: WaveHistory] = [:]
    private(set) var inputNames: [(id: String, name: String)] = []
    private(set) var computerAudioSilent = false
    private(set) var computerAudioFailure: String?
    private(set) var micPermission: AVAuthorizationStatus = .notDetermined
    var errorMessage: String?
    private(set) var lastSaved: URL?
    private(set) var orphans: [SessionRecord] = []

    var onboardingDone: Bool {
        get { UserDefaults.standard.bool(forKey: "onboardingDone") }
        set { UserDefaults.standard.set(newValue, forKey: "onboardingDone") }
    }
    var compactVisible = false { didSet { CompactPanelController.shared.setVisible(compactVisible, controller: self) } }

    private var mics: [MicCapture] = []
    private var tap: SystemAudioTap?
    private var sinks: [TrackSink] = []
    private var session: SessionRecord?
    private var store: SessionStore
    private var startUptime = 0.0
    private var pausedTotal = 0.0
    private var pausedAt: Double?
    private var uiTimer: Timer?
    private var fillTimer: DispatchSourceTimer?
    private var monitoring = false
    private var stopObserving: (() -> Void)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = SessionStore(root: support.appendingPathComponent("Meeting Recorder/Recordings", isDirectory: true))
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        refreshDevices()
        refreshOrphans()
    }

    static var meetingsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Meetings", isDirectory: true)
    }

    var isRecording: Bool { phase == .recording || phase == .paused }
    var clock: String { Naming.formatElapsed(elapsed) }

    // MARK: Devices and monitoring

    func refreshDevices() {
        microphones = AudioDevices.microphones()
        let chosen = MicrophoneChoice.pick(present: microphones, defaultID: AudioDevices.defaultInputUID(), chosen: chosenMics.isEmpty ? nil : Array(chosenMics))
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
        waves = Dictionary(uniqueKeysWithValues: sinks.map { ($0.id, WaveHistory()) })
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
        sinks = []; inputNames = []; waves = [:]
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
            sinks.forEach { $0.tick() }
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
            let peak = sink.takePeak()
            // Waves freeze while paused.
            if phase != .paused { waves[sink.id, default: WaveHistory()].push(Meter.level(peak: peak)) }
        }
        if isRecording {
            let now = TrackSink.now
            let paused = pausedAt.map { now - $0 } ?? 0
            elapsed = Int(now - startUptime - pausedTotal - paused)
        }
        if let tap, !computerAudioSilent, tap.sink.silentFor(atLeast: 8) { computerAudioSilent = true }
        if let tap, computerAudioSilent, !tap.sink.silentFor(atLeast: 8) { computerAudioSilent = false }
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
        let record = SessionRecord(
            title: finalTitle, startedAt: .now, format: format, language: language,
            tracks: chosen.map { TrackInfo(kind: $0.kind, file: "\($0.kind == .computer ? "computer" : "mic-\(micNumber($0))").raw", deviceName: $0.name) },
            pid: ProcessInfo.processInfo.processIdentifier)
        do {
            let dir = try store.create(record)
            for (sink, info) in zip(chosen, record.tracks) {
                sink.beginRecording(writer: try RawTrackWriter(url: dir.appendingPathComponent(info.file)))
            }
        } catch {
            chosen.forEach { $0.endRecording() }
            errorMessage = error.localizedDescription
            return
        }
        session = record
        startUptime = TrackSink.now; pausedTotal = 0; pausedAt = nil; elapsed = 0
        phase = .recording
        lastSaved = nil
    }

    private func micNumber(_ sink: TrackSink) -> Int {
        (sinks.filter { $0.kind == .mic }.firstIndex { $0 === sink } ?? 0) + 1
    }

    func togglePause() {
        switch phase {
        case .recording:
            pausedAt = TrackSink.now; phase = .paused
            sinks.forEach { $0.setPaused(true) }
        case .paused:
            if let pausedAt { pausedTotal += TrackSink.now - pausedAt }
            pausedAt = nil; phase = .recording
            sinks.forEach { $0.setPaused(false) }
        default: break
        }
    }

    func stop() {
        guard isRecording, let record = session else { return }
        phase = .saving
        sinks.forEach { $0.endRecording() }
        session = nil
        Task { await save(record) }
    }

    private func save(_ record: SessionRecord) async {
        let dir = store.directory(of: record)
        let root = Self.meetingsRoot
        do {
            let folder = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                return try Exporter(meetingsRoot: root).export(record, sessionDirectory: dir)
            }.value
            store.remove(record)
            lastSaved = folder
            title = ""
        } catch ExportError.nothingRecorded {
            store.remove(record)
            errorMessage = String(localized: "Nothing was recorded.")
        } catch {
            // The raw tracks stay, so the next launch offers to save them again.
            errorMessage = String(localized: "The meeting could not be saved: \(error.localizedDescription). The recording is kept and can be saved on the next launch.")
        }
        if phase == .saving { phase = .idle }
    }

    func discard() {
        guard isRecording, let record = session else { return }
        sinks.forEach { $0.endRecording() }
        session = nil
        store.remove(record)
        phase = .idle; elapsed = 0
    }

    // MARK: Crash recovery

    private func refreshOrphans() {
        orphans = store.orphans { pid in pid == ProcessInfo.processInfo.processIdentifier ? false : kill(pid, 0) == 0 }
    }

    func duration(of record: SessionRecord) -> Int { store.duration(of: record) }

    func saveOrphan(_ record: SessionRecord) {
        orphans.removeAll { $0.id == record.id }
        Task { await save(record) }
    }
    func discardOrphan(_ record: SessionRecord) { store.remove(record); orphans.removeAll { $0.id == record.id } }
    func postponeOrphan(_ record: SessionRecord) { orphans.removeAll { $0.id == record.id } }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
