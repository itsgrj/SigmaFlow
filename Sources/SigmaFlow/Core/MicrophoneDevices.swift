import CoreAudio
import Foundation

/// One input device, identified by its stable CoreAudio UID. Names are what the user
/// recognizes; UIDs are what survive replugging and reboots.
struct MicrophoneDevice: Identifiable, Hashable, Sendable {
    let uid: String
    let name: String

    var id: String { uid }
}

/// CoreAudio enumeration for the Settings page and capture-time device selection.
/// Every capture (dictation, meetings, live notes) asks `captureUID(chosen:)` at each open.
enum MicrophoneDevices {
    /// Every device on the system that has at least one input channel.
    static func all() -> [MicrophoneDevice] {
        deviceIDs().compactMap { id in
            guard hasInputChannels(id),
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(id, kAudioObjectPropertyName)
            else { return nil }
            return MicrophoneDevice(uid: uid, name: name)
        }
    }

    /// Resolves a stored UID back to the live device, or nil if it's unplugged.
    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { stringProperty($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// The microphone to record from, given the one picked in Settings (nil is Automatic).
    ///
    /// **Automatic skips a Bluetooth headset's mic** (8 Dec 2026). With AirPods as the system
    /// input, macOS switches them into call mode on every press and back 2 s after it; until
    /// the link is up (0.5 to 1.4 s, measured) coreaudiod feeds the app silence, so a short
    /// dictation lost most of its words and came out NOTHING HEARD. The music also drops to
    /// call quality each time. While the system input is Bluetooth, the Mac's own mic is used
    /// instead; a Mac with none keeps the system's. A microphone picked by name is always
    /// used while it is connected, AirPods included.
    ///
    /// Returns nil for "the system default as it is".
    static func captureUID(chosen: String?) -> String? {
        if let chosen, audioDeviceID(forUID: chosen) != nil { return chosen }
        guard let input = defaultInputDevice(), isBluetooth(input),
              let builtIn = builtInMicrophone()
        else { return nil }
        return stringProperty(builtIn, kAudioDevicePropertyDeviceUID)
    }

    /// The device a capture with this choice opens: `captureUID`'s pick, else the system's
    /// input as it is now. Nil only when the Mac has no microphone at all.
    static func captureDevice(chosen: String?) -> AudioDeviceID? {
        captureUID(chosen: chosen).flatMap(audioDeviceID(forUID:)) ?? defaultInputDevice()
    }

    /// The name of the microphone a capture with this choice will hear, for the log.
    static func describeCapture(chosen: String?) -> String {
        captureDevice(chosen: chosen).map(describe) ?? "no microphone"
    }

    /// A device's name for the log, marked when it is Bluetooth.
    static func describe(_ id: AudioDeviceID) -> String {
        let name = stringProperty(id, kAudioObjectPropertyName) ?? "unnamed"
        return isBluetooth(id) ? "\(name) (Bluetooth)" : name
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        ) == noErr, id != 0 else { return nil }
        return id
    }

    private static func transportType(_ id: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let transport = transportType(id)
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func builtInMicrophone() -> AudioDeviceID? {
        deviceIDs().first { transportType($0) == kAudioDeviceTransportTypeBuiltIn && hasInputChannels($0) }
    }

    // MARK: - CoreAudio plumbing

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }
        return ids
    }

    private static func hasInputChannels(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else {
            return false
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else {
            return false
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func stringProperty(
        _ id: AudioDeviceID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }
}
