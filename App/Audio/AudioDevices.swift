import CoreAudio
import Foundation

enum AudioDevices {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func hasInput(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr && size > 0
    }

    static func allDevices() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids
    }

    /// The tap's own aggregate device has an input stream and is listed to this process; it is not a
    /// microphone, and listing it makes every rebuild of the tap look like a new device and start another.
    static let tapUIDPrefix = "com.meetingrecorder.tap."

    /// Core Audio makes a private aggregate named after this process (CADefaultDeviceAggregate-<pid>-<n>)
    /// while a Bluetooth headset's microphone is in use; it mirrors the headset and is not a second input.
    static let systemAggregatePrefix = "CADefaultDeviceAggregate"

    static func microphones() -> [Core.Microphone] {
        allDevices().filter(hasInput).compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(tapUIDPrefix), !uid.hasPrefix(systemAggregatePrefix) else { return nil }
            return Core.Microphone(id: uid, name: string(id, kAudioObjectPropertyName) ?? uid)
        }
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        allDevices().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var addr = address(selector)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func defaultInputUID() -> String? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice).flatMap { string($0, kAudioDevicePropertyDeviceUID) } }
    static func defaultOutputUID() -> String? { defaultDevice(kAudioHardwarePropertyDefaultOutputDevice).flatMap { string($0, kAudioDevicePropertyDeviceUID) } }

    /// Calls `handler` on the main queue when the device list or a default changes.
    static func observe(_ selectors: [AudioObjectPropertySelector], handler: @escaping @Sendable () -> Void) -> () -> Void {
        var registered: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
        for selector in selectors {
            var addr = address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
            registered.append((addr, block))
        }
        return {
            for (address, block) in registered {
                var addr = address
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
            }
        }
    }
}
