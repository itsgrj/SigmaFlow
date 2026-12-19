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
///
/// **What the microphone sent is measured** (8 Dec 2026). Every run keeps its peak, its
/// average level and how long it ran as exact digital silence, so `report` can tell a mic that
/// sent nothing (a muted filter, AirPods mid-switch) from a person who said nothing, and the
/// log says which. Real microphones never reach -100 dBFS: a quiet room sits near -70.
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
    /// What the microphone sent this run. Written on the audio thread, read on the main one.
    private let stats = Mutex(Stats())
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

    /// Below this a buffer's loudest sample counts as digital silence: -100 dBFS.
    static let digitalSilence: Float = 1e-5

    private struct Stats {
        var openedAt = Date()
        var seconds: Double = 0
        var sumSquares: Double = 0
        var samples: Double = 0
        var peak: Float = 0
        /// Seconds of digital silence since the last buffer with any sound in it (or the open).
        var silentRun: Double = 0
        /// Seconds from the open to the first buffer with sound in it.
        var firstSound: Double?
    }

    /// One run's audio, as the microphone delivered it (before conversion).
    struct Report: Sendable {
        let microphone: String
        let seconds: Double
        let peakDB: Double
        let averageDB: Double
        let firstSound: Double?
        /// The whole run was digital silence: the mic sent nothing, not quiet.
        var allSilent: Bool { seconds > 0.3 && firstSound == nil }

        var logLine: String {
            let first = firstSound.map { String(format: "%.2f s", $0) } ?? "never"
            return String(
                format: "mic %@: %.1f s, peak %.0f dB, average %.0f dB, first sound at %@%@",
                microphone, seconds, peakDB, averageDB, first, allSilent ? ", ALL DIGITAL SILENCE" : ""
            )
        }
    }

    /// The microphone this run is recording from, named for the log.
    private var microphoneName = ""

    /// This run so far. Ask before `stop()`, or after it: the numbers stay until the next start.
    var report: Report {
        let now = stats.withLock { $0 }
        let mean = now.samples > 0 ? now.sumSquares / now.samples : 0
        return Report(
            microphone: microphoneName,
            seconds: now.seconds,
            peakDB: 20 * log10(max(Double(now.peak), 1e-7)),
            averageDB: 10 * log10(max(mean, 1e-14)),
            firstSound: now.firstSound
        )
    }

    /// Seconds of unbroken digital silence up to now, from the open or the last sound.
    var digitalSilenceSeconds: TimeInterval {
        stats.withLock { $0.silentRun }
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
        stats.withLock { $0 = Stats() }

        try openWithFreshEngineIfNeeded(outputFormat: outputFormat)
        isRunning = true
    }

    /// Stops and opens the microphone again, keeping the run's callbacks. Called on a device
    /// change, and by the controller when no audio has arrived for a while.
    /// `fresh` builds a new engine first: a voice filter macOS attached to the old one can go
    /// on sending silence (30 Nov 2026) until the app's audio is set up from scratch.
    func reopen(reason: String, fresh: Bool = false) {
        guard isRunning, let outputFormat else { return }
        guard reopens < Self.reopenLimit else {
            Log.audio.error("capture: not reopening again (\(reason, privacy: .public))")
            return
        }
        reopens += 1
        if fresh {
            rebuildEngine()
        } else {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        stats.withLock { $0.silentRun = 0 }
        do {
            try openWithFreshEngineIfNeeded(outputFormat: outputFormat)
            Log.audio.notice("capture reopened: \(reason, privacy: .public)")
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
        // since it was picked) falls back to Automatic rather than failing. Asked at every
        // open, so AirPods connecting mid-run still leave the Mac's own mic in use.
        microphoneName = MicrophoneDevices.describeCapture(chosen: inputDeviceUID)
        if let captureUID = MicrophoneDevices.captureUID(chosen: inputDeviceUID) {
            if var deviceID = MicrophoneDevices.audioDeviceID(forUID: captureUID),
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

    /// Stops the run and lets go of the microphone completely. A stopped engine keeps its
    /// input node, which follows the system's default input: when AirPods connected and became
    /// it, macOS rebuilt that idle node on their mic and put them in call mode, and every app's
    /// sound played at call quality until the next dictation (found 19 Dec 2026, 8 of 8 call
    /// mode switches in three days). A fresh engine with its input never touched holds nothing.
    func stop() {
        guard isRunning else { return }
        rebuildEngine()
        isRunning = false
        converter = nil
        onBuffer = nil
        onLevel = nil
        Log.audio.info("capture stopped")
    }

    // MARK: - Audio thread

    private func handle(_ buffer: AVAudioPCMBuffer) {
        lastAudio.withLock { $0 = Date() }
        measure(buffer)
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

    /// Adds one buffer to the run's numbers: peak, energy, and how long it has been silent.
    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var peak: Float = 0
        var sum: Double = 0
        for i in 0..<count {
            let sample = channel[i]
            peak = max(peak, abs(sample))
            sum += Double(sample * sample)
        }
        let seconds = Double(count) / buffer.format.sampleRate
        stats.withLock { stats in
            stats.seconds += seconds
            stats.sumSquares += sum
            stats.samples += Double(count)
            stats.peak = max(stats.peak, peak)
            if peak < Self.digitalSilence {
                stats.silentRun += seconds
            } else {
                stats.silentRun = 0
                if stats.firstSound == nil {
                    stats.firstSound = Date().timeIntervalSince(stats.openedAt)
                }
            }
        }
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
