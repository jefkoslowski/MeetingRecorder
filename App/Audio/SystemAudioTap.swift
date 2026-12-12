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

    @discardableResult
    func start() -> Bool {
        stopObserving = AudioDevices.observe([kAudioHardwarePropertyDefaultOutputDevice]) { [weak self] in self?.rebuild() }
        return build()
    }

    private func rebuild() {
        teardown()
        build()
    }

    @discardableResult
    private func build() -> Bool {
        lock.lock(); defer { lock.unlock() }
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
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd), let converter = PCMConverter(from: format) else {
            failureText = String(localized: "The Mac's audio format could not be read."); teardownLocked(); return false
        }

        let sink = sink
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
            // The buffer list belongs to Core Audio for this call only; convert before returning.
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            sink.receive(converter.convert(buffer))
        }
        guard status == noErr else { failureText = String(localized: "The Mac's audio could not be captured (error \(status))."); teardownLocked(); return false }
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
    }

    private func teardown() { lock.lock(); teardownLocked(); lock.unlock() }

    func stop() {
        stopObserving?(); stopObserving = nil
        teardown()
    }
}
