import AVFoundation
import CoreAudio

/// The Mac's audio, as one track: a Core Audio process tap on every process
/// except this app, read through a private aggregate device. It follows the
/// default output device and rebuilds itself when that changes.
final class SystemAudioTap: @unchecked Sendable {
    let sink = TrackSink(id: "computer", kind: .computer, name: String(localized: "Computer audio"))

    private let lock = NSLock()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var stopObserving: (() -> Void)?
    private let queue = DispatchQueue(label: "meeting-recorder.tap", qos: .userInteractive)
    private var failureText: String?
    /// Why the tap is not running, or nil. Reads under the lock that `build` and teardown hold, so it never sees a half-finished rebuild.
    var failure: String? { lock.lock(); defer { lock.unlock() }; return failureText }

    private var running = false
    private var builtRate = 0.0
    private var feed: CaptureFeed?

    @discardableResult
    func start() -> Bool {
        stopObserving = AudioDevices.observe([kAudioHardwarePropertyDefaultOutputDevice]) { [weak self] in self?.rebuild() }
        lock.lock(); defer { lock.unlock() }
        running = true
        return buildLocked()
    }

    /// Teardown and build under one hold of the lock, so a rebuild from the observer and one from
    /// `restartIfRateChanged` cannot interleave into two taps.
    private func rebuild() {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        teardownLocked()
        buildLocked()
    }

    /// Rate the aggregate device actually runs at, or nil if unreadable.
    private func nominalRate() -> Double? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard aggregateID != kAudioObjectUnknown, AudioObjectGetPropertyData(aggregateID, &addr, 0, nil, &size, &rate) == noErr, rate > 0 else { return nil }
        return rate
    }

    /// A Bluetooth headset drops to a lower rate when its microphone opens and returns when it
    /// closes. The aggregate follows that rate but the tap's own format and the default output
    /// stay the same, so nothing notifies; frames at 16 kHz read as 48 kHz play three times too
    /// fast. Polled from the 100 ms fill timer, since there is no change notice to listen for. The rebuilt
    /// tap rearms its sink, so the time the rebuild took is made up with silence at its first chunk.
    func restartIfRateChanged() {
        lock.lock()
        let rate = nominalRate(), built = builtRate
        lock.unlock()
        guard let rate, rate != built else { return }
        rebuild()
    }

    @discardableResult
    private func buildLocked() -> Bool {
        guard let outputUID = AudioDevices.defaultOutputUID() else { failureText = String(localized: "No output device is available."); return false }

        // Our own sound (alerts, previews) must not loop back into the recording.
        var excluded: [AudioObjectID] = []
        var pid = ProcessInfo.processInfo.processIdentifier
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object) == noErr, object != kAudioObjectUnknown {
            excluded.append(object)
        }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.name = "Meeting Recorder"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { failureText = String(localized: "The Mac's audio could not be captured (error \(status))."); return false }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting Recorder tap",
            kAudioAggregateDeviceUIDKey: AudioDevices.tapUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { failureText = String(localized: "The Mac's audio could not be captured (error \(status))."); destroyTap(); return false }

        var formatAddr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tapID, &formatAddr, 0, nil, &asbdSize, &asbd)
        // The IO callback delivers frames at the aggregate's rate; the tap's own format property can disagree.
        if let rate = nominalRate() { asbd.mSampleRate = rate }
        builtRate = asbd.mSampleRate
        let sink = sink
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd),
              let feed = CaptureFeed(format: format, deliver: { samples, hostTime in sink.receive(samples, hostTime: hostTime) })
        else {
            failureText = String(localized: "The Mac's audio format could not be read."); teardownLocked(); return false
        }
        self.feed = feed

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, inputTime, _, _ in
            // The buffer list belongs to Core Audio for this call only; convert before returning.
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            let stamp = inputTime.pointee
            feed.receive(buffer, hostTime: stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : 0)
        }
        guard status == noErr else { failureText = String(localized: "The Mac's audio could not be captured (error \(status))."); teardownLocked(); return false }
        sink.rearm()
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { failureText = String(localized: "The Mac's audio could not be captured (error \(status))."); teardownLocked(); return false }
        failureText = nil
        return true
    }

    private func destroyTap() {
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown) }
    }

    private func teardownLocked() {
        if aggregateID != kAudioObjectUnknown {
            if let procID { AudioDeviceStop(aggregateID, procID); AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        destroyTap()
        feed = nil
    }

    func stop() {
        stopObserving?(); stopObserving = nil
        lock.lock(); defer { lock.unlock() }
        running = false
        let feed = feed
        teardownLocked()
        feed?.finish()
    }
}
