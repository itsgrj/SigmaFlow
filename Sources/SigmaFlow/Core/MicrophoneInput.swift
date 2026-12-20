import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// One microphone, opened by its device through Core Audio's HAL output unit (AUHAL), never
/// through the system's default input. Dictation (`AudioCapture`) and meetings and live notes
/// (`MeetingRecorder`) both record through it.
///
/// **Why not AVAudioEngine** (20 Dec 2026). Its input node is built on the default input
/// first and only then pointed at the chosen mic. With AirPods as the default input, that first
/// moment registered an input on them and macOS switched them into call mode for about 0.4 s at
/// every press, a dropout in whatever was playing. Idle, the node kept following the default
/// input and held AirPods in call mode for minutes or hours after they connected, every app's
/// sound at call quality (8 of 8 switches in three days, 19 Dec 2026). AUHAL is told its device
/// before it is initialized, so no other microphone is ever touched, and disposing of it lets
/// go of that one completely.
///
/// Core Audio calls the input callback on its real-time thread in slices of about 10 ms. They
/// are gathered into chunks of `chunkSeconds` in a buffer made up front, and each full chunk is
/// copied and handed to `handler` on `queue`, in order, off the real-time thread. `stop()`
/// hands on what is left; drain `queue` after it before tearing down what the handler uses.
///
/// **Keep a stopped input for the next run** when `isReusable`. Inside the app, a newly built
/// input on the Mac's own mic sent 0.85 to 1.9 s of exact zeros before any sound (20 Dec 2026,
/// `--mic-check`; the same unit in a bare process started in 0.13 s, so it is the app's own
/// audio setup warming up), and the first words of a dictation went with it. A kept one starts
/// in about 0.1 s, as AVAudioEngine's long-lived engine did. Stopped, it holds only its own
/// device: no other mic, no recording indicator.
///
/// AVAudioEngine also posted a configuration change when devices changed. Here
/// `onDeviceChange` says, on the main queue, that the device went away, changed its rate, or
/// the system's input changed; the owner decides whether to reopen.
final class MicrophoneInput: @unchecked Sendable {
    enum Change: Sendable {
        /// The system's default input is now another device. Often nothing to do: Automatic
        /// may still pick this one (AirPods connecting while the Mac's mic records).
        case defaultInput
        /// The device was unplugged or switched off.
        case deviceGone
        /// The device's sample rate changed, so its buffers no longer match `format`.
        case rateChanged

        var reason: String {
            switch self {
            case .defaultInput: "the system's microphone changed"
            case .deviceGone: "the microphone went away"
            case .rateChanged: "the microphone changed its sample rate"
            }
        }
    }

    let deviceID: AudioDeviceID
    /// The device's own rate and channel count, as float32 non-interleaved.
    let format: AVAudioFormat
    /// Called on the main queue. Set before `start()`.
    var onDeviceChange: (@Sendable (Change) -> Void)?

    private let unit: AudioUnit
    private let queue: DispatchQueue
    private let handler: @Sendable (AVAudioPCMBuffer) -> Void
    /// The real-time thread renders each slice here, then copies it into `gather`.
    private nonisolated(unsafe) let slice: AVAudioPCMBuffer
    private nonisolated(unsafe) let gather: AVAudioPCMBuffer
    private let chunkFrames: AVAudioFrameCount
    private var isRunning = false
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// The most frames Core Audio may hand over in one slice. Devices run at 512 or fewer.
    private static let maxSlice: UInt32 = 8192

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init(
        deviceID: AudioDeviceID, chunkSeconds: Double, queue: DispatchQueue,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw Failure(message: "Core Audio has no input unit.")
        }
        var made: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &made), "making the input unit")
        guard let unit = made else { throw Failure(message: "Core Audio made no input unit.") }

        do {
            // Input on (element 1), output off (element 0): this unit only listens.
            var on: UInt32 = 1
            var off: UInt32 = 0
            let flagSize = UInt32(MemoryLayout<UInt32>.size)
            try Self.check(AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, flagSize
            ), "turning input on")
            try Self.check(AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, flagSize
            ), "turning output off")

            // The device, before anything else reads a format: this is the whole point.
            var device = deviceID
            try Self.check(AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &device, UInt32(MemoryLayout<AudioDeviceID>.size)
            ), "choosing the microphone")

            // What the device sends, read on the unit's input side.
            var hardware = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check(AudioUnitGetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size
            ), "reading the microphone's format")
            // Mid-switch, a device can report no format at all.
            guard hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0,
                  let native = AVAudioFormat(
                      commonFormat: .pcmFormatFloat32, sampleRate: hardware.mSampleRate,
                      channels: hardware.mChannelsPerFrame, interleaved: false)
            else {
                throw Failure(message: "The microphone isn\u{2019}t ready.")
            }

            // Delivered as float32 non-interleaved at the device's own rate; the owners convert.
            var delivered = native.streamDescription.pointee
            try Self.check(AudioUnitSetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                &delivered, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            ), "setting the delivered format")

            var maxSlice = Self.maxSlice
            try Self.check(AudioUnitSetProperty(
                unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                &maxSlice, UInt32(MemoryLayout<UInt32>.size)
            ), "setting the slice size")

            let chunkFrames = AVAudioFrameCount(max(1, (hardware.mSampleRate * chunkSeconds).rounded()))
            guard let slice = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: Self.maxSlice),
                  let gather = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: chunkFrames + Self.maxSlice)
            else {
                throw Failure(message: "Couldn\u{2019}t make room for the microphone\u{2019}s audio.")
            }

            self.deviceID = deviceID
            self.format = native
            self.unit = unit
            self.queue = queue
            self.handler = handler
            self.slice = slice
            self.gather = gather
            self.chunkFrames = chunkFrames
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }

        var callback = AURenderCallbackStruct(
            inputProc: microphoneInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        do {
            try Self.check(AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)
            ), "setting the input callback")
            try Self.check(AudioUnitInitialize(unit), "preparing the microphone")
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    deinit {
        stop()
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    func start() throws {
        guard !isRunning else { return }
        gather.frameLength = 0
        try Self.check(AudioOutputUnitStart(unit), "starting the microphone")
        isRunning = true
        listen()
    }

    /// Stops the device, hands on the last partial chunk, and stops listening for changes.
    /// After it returns the real-time thread calls nothing; `queue` may still hold chunks.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        AudioOutputUnitStop(unit)
        stopListening()
        if gather.frameLength > 0 { flush() }
    }

    /// Whether this stopped input can record again as it is: its device is still there and
    /// still sends the format it was built for. Checked before reusing it for the next run.
    var isReusable: Bool {
        guard Self.isAlive(deviceID) else { return false }
        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(
            unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size
        ) == noErr else { return false }
        return hardware.mSampleRate == format.sampleRate
            && hardware.mChannelsPerFrame == format.channelCount
    }

    // MARK: - Real-time thread

    fileprivate func render(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timestamp: UnsafePointer<AudioTimeStamp>,
        bus: UInt32,
        frames: UInt32
    ) -> OSStatus {
        guard frames > 0, frames <= slice.frameCapacity else { return noErr }
        // The frame count first, and the list read once: each read of `mutableAudioBufferList`
        // sets its byte sizes from `frameLength`, and a size of 0 makes the render fail (-50).
        slice.frameLength = frames
        let bufferList = slice.mutableAudioBufferList
        let list = UnsafeMutableAudioBufferListPointer(bufferList)
        let bytes = frames * UInt32(MemoryLayout<Float>.size)
        for index in 0..<list.count { list[index].mDataByteSize = bytes }
        let status = AudioUnitRender(unit, flags, timestamp, bus, frames, bufferList)
        guard status == noErr else { return status }

        guard let from = slice.floatChannelData, let to = gather.floatChannelData else { return noErr }
        let at = Int(gather.frameLength)
        let room = Int(gather.frameCapacity) - at
        let count = min(Int(frames), room)
        for channel in 0..<Int(format.channelCount) {
            (to[channel] + at).update(from: from[channel], count: count)
        }
        gather.frameLength += AVAudioFrameCount(count)
        if gather.frameLength >= chunkFrames { flush() }
        return noErr
    }

    /// Copies what has gathered into a buffer of its own and hands it on, in order.
    private func flush() {
        let frames = gather.frameLength
        gather.frameLength = 0
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let from = gather.floatChannelData, let to = copy.floatChannelData
        else { return }
        copy.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            to[channel].update(from: from[channel], count: Int(frames))
        }
        nonisolated(unsafe) let chunk = copy
        let handler = handler
        queue.async { handler(chunk) }
    }

    // MARK: - Device changes

    private func listen() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        add(system, kAudioHardwarePropertyDefaultInputDevice) { [weak self] in
            self?.report(.defaultInput)
        }
        add(deviceID, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
            guard let self, !Self.isAlive(self.deviceID) else { return }
            self.report(.deviceGone)
        }
        let rate = format.sampleRate
        add(deviceID, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            guard let self, Self.nominalRate(self.deviceID) != rate else { return }
            self.report(.rateChanged)
        }
    }

    private func report(_ change: Change) {
        guard isRunning else { return }
        onDeviceChange?(change)
    }

    private func add(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ action: @escaping @Sendable () -> Void
    ) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        if AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr {
            listeners.append((object, address, block))
        }
    }

    private func stopListening() {
        for (object, address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
        }
        listeners.removeAll()
    }

    private static func isAlive(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    private static func nominalRate(_ device: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr else { return 0 }
        return rate
    }

    private static func check(_ status: OSStatus, _ step: String) throws {
        guard status != noErr else { return }
        throw Failure(message: "The microphone failed while \(step) (\(status)).")
    }
}

/// Core Audio's input callback: a plain function, so it captures nothing.
private func microphoneInputCallback(
    refCon: UnsafeMutableRawPointer,
    flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    timestamp: UnsafePointer<AudioTimeStamp>,
    bus: UInt32,
    frames: UInt32,
    data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let input = Unmanaged<MicrophoneInput>.fromOpaque(refCon).takeUnretainedValue()
    return input.render(flags: flags, timestamp: timestamp, bus: bus, frames: frames)
}
