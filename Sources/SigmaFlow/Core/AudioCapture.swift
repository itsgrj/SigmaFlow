import AudioToolbox
import AVFoundation
import Foundation
import Synchronization

/// Microphone capture with on-the-fly conversion to whatever format the speech engine wants.
///
/// The tap runs on a real-time audio thread, so everything it touches lives behind
/// `nonisolated(unsafe)` and is only ever mutated from that one thread.
///
/// **A device change reopens the microphone.** When AirPods connect (or anything else changes
/// the system's audio setup) AVAudioEngine stops itself and posts
/// `AVAudioEngineConfigurationChange`; nothing restarts it. On 26 Nov 2026 that happened 0.1 s
/// into a 100 s dictation and the whole of it reached the model as nothing. The engine is now
/// reopened on that notice, on the chosen microphone again, and `secondsSinceAudio` lets the
/// controller notice a stall the notice didn't announce.
///
/// **A microphone that won't start gets a new engine** (5 Dec 2026). The engine lives for the
/// app's whole run, and when AirPods reconnected it kept the device it had built around them;
/// every press after that failed in `engine.start()` with CoreAudio error 35, and the overlay
/// showed "com.apple.coreaudio.avfaudio error 35" until SigmaFlow was restarted. A failed start
/// now throws the engine away, builds a fresh one on the current devices and tries once more.
final class AudioCapture: @unchecked Sendable {
    private var engine = AVAudioEngine()
    private nonisolated(unsafe) var converter: AVAudioConverter?
    private nonisolated(unsafe) var outputFormat: AVAudioFormat?
    private var isRunning = false
    /// The microphone picked in Settings, kept for reopening after a device change.
    private var inputDeviceUID: String?
    /// Reopens in this run, capped so a device that keeps changing can't loop forever.
    private var reopens = 0
    private static let reopenLimit = 8
    /// When the last buffer arrived from the microphone (or the capture opened).
    private let lastAudio = Mutex(Date.distantPast)
    private var configObserver: (any NSObjectProtocol)?

    /// Called on the audio thread with each converted buffer.
    private nonisolated(unsafe) var onBuffer: (@Sendable (AudioChunk) -> Void)?
    /// Called on the audio thread with a 0…1 RMS level, for the HUD waveform.
    private nonisolated(unsafe) var onLevel: (@Sendable (Float) -> Void)?

    /// The microphone wouldn't start, even on a fresh engine. Says so in words, for the overlay.
    struct StartFailure: LocalizedError {
        let underlying: any Error
        var errorDescription: String? {
            "The microphone didn\u{2019}t start. Hold the key again, or choose another microphone in Settings."
        }
    }

    init() {
        observeConfiguration()
    }

    private func observeConfiguration() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.reopen(reason: "the audio device changed")
        }
    }

    /// Replaces the engine with a new one, built on the devices as they are now.
    private func rebuildEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        observeConfiguration()
    }

    /// Opens the microphone; a failure gets one more try on a fresh engine.
    private func openWithFreshEngineIfNeeded(outputFormat: AVAudioFormat) throws {
        do {
            try open(outputFormat: outputFormat)
        } catch {
            Log.audio.error("capture: start failed (\(error.localizedDescription, privacy: .public)), trying a fresh engine")
            rebuildEngine()
            do {
                try open(outputFormat: outputFormat)
                Log.audio.info("capture: started on a fresh engine")
            } catch {
                Log.audio.error("capture: fresh engine failed too (\(error.localizedDescription, privacy: .public))")
                rebuildEngine()
                throw StartFailure(underlying: error)
            }
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    /// Seconds since the microphone last delivered audio. Buffers keep coming through silence,
    /// so a long gap means the capture itself has stopped.
    var secondsSinceAudio: TimeInterval {
        Date().timeIntervalSince(lastAudio.withLock { $0 })
    }

    func start(
        outputFormat: AVAudioFormat,
        inputDeviceUID: String? = nil,
        onBuffer: @escaping @Sendable (AudioChunk) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        guard !isRunning else { return }

        self.onBuffer = onBuffer
        self.onLevel = onLevel
        self.outputFormat = outputFormat
        self.inputDeviceUID = inputDeviceUID
        reopens = 0

        try openWithFreshEngineIfNeeded(outputFormat: outputFormat)
        isRunning = true
    }

    /// Stops and opens the microphone again, keeping the run's callbacks. Called on a device
    /// change, and by the controller when no audio has arrived for a while.
    func reopen(reason: String) {
        guard isRunning, let outputFormat else { return }
        guard reopens < Self.reopenLimit else {
            Log.audio.error("capture: not reopening again (\(reason, privacy: .public))")
            return
        }
        reopens += 1
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try openWithFreshEngineIfNeeded(outputFormat: outputFormat)
            Log.audio.info("capture reopened: \(reason, privacy: .public)")
        } catch {
            Log.audio.error("capture: couldn't reopen (\(reason, privacy: .public)): \(error.localizedDescription)")
        }
    }

    /// Points the input at the chosen microphone, builds the converter for its format, and
    /// starts the engine with the tap installed.
    private func open(outputFormat: AVAudioFormat) throws {
        let input = engine.inputNode

        // Point the input node at the chosen microphone before reading its format —
        // switching devices changes the native sample rate. A missing device (unplugged
        // since it was picked) falls back to the system default rather than failing.
        if let inputDeviceUID {
            if var deviceID = MicrophoneDevices.audioDeviceID(forUID: inputDeviceUID),
               let unit = input.audioUnit {
                let status = AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                if status != noErr {
                    Log.audio.error("couldn't select microphone (\(status)) — using system default")
                }
            } else {
                Log.audio.info("selected microphone not connected — using system default")
            }
        }

        let nativeFormat = input.outputFormat(forBus: 0)
        // Mid-switch, a device can report no format at all; a tap on it would throw.
        guard nativeFormat.sampleRate > 0, nativeFormat.channelCount > 0 else {
            throw NSError(domain: "AudioCapture", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "The microphone isn\u{2019}t ready.",
            ])
        }

        converter = nativeFormat == outputFormat
            ? nil
            : AVAudioConverter(from: nativeFormat, to: outputFormat)

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: nativeFormat) { [weak self] buffer, _ in
            self?.handle(buffer)
        }

        engine.prepare()
        try engine.start()
        lastAudio.withLock { $0 = Date() }
        Log.audio.info("capture started — native \(nativeFormat.sampleRate)Hz → engine \(outputFormat.sampleRate)Hz")
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        converter = nil
        onBuffer = nil
        onLevel = nil
        Log.audio.info("capture stopped")
    }

    // MARK: - Audio thread

    private func handle(_ buffer: AVAudioPCMBuffer) {
        lastAudio.withLock { $0 = Date() }
        onLevel?(Self.rms(of: buffer))

        guard let outputFormat else { return }

        // AVAudioEngine reuses the tap's buffer as soon as this returns, so the engine
        // must never see it directly — copy when no conversion would otherwise allocate.
        guard let converter else {
            if let copy = Self.copy(buffer) {
                onBuffer?(AudioChunk(buffer: copy))
            }
            return
        }

        // Output frame count scales with the sample-rate ratio; round up so we never clip.
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        // The input block runs synchronously inside `convert`, on this thread.
        nonisolated(unsafe) let input = buffer
        let consumed = Latch()
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            guard !consumed.take() else {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return input
        }

        if let error {
            Log.audio.error("conversion failed: \(error.localizedDescription)")
            return
        }
        guard status != .error, converted.frameLength > 0 else { return }
        onBuffer?(AudioChunk(buffer: converted))
    }

    /// Deep-copies a tap buffer into storage we own.
    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return nil }

        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)

        if let source = buffer.floatChannelData, let destination = copy.floatChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else if let source = buffer.int16ChannelData, let destination = copy.int16ChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else if let source = buffer.int32ChannelData, let destination = copy.int32ChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else {
            return nil
        }

        return copy
    }

    /// One-shot flag. Only touched from the audio thread inside a synchronous call.
    private final class Latch: @unchecked Sendable {
        private var fired = false
        /// - Returns: the value *before* this call, then latches to `true`.
        func take() -> Bool {
            defer { fired = true }
            return fired
        }
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<count {
            let sample = channel[i]
            sum += sample * sample
        }
        let rms = (sum / Float(count)).squareRoot()

        // Map roughly -50…0 dBFS onto 0…1 so quiet speech still moves the meter.
        let db = 20 * log10(max(rms, 1e-7))
        return max(0, min(1, (db + 50) / 50))
    }
}
