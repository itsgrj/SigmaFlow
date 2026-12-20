import AudioToolbox
import AVFoundation
import Foundation
import Synchronization

/// Microphone capture with on-the-fly conversion to whatever format the speech engine wants.
///
/// The microphone is a `MicrophoneInput`: Core Audio's input unit opened on one device, so a
/// Bluetooth headset that is the system's input is never touched while the Mac's own mic
/// records (20 Dec 2026; AVAudioEngine dropped AirPods into call mode at every press and held
/// them there while idle, see `MicrophoneInput`). It hands over about 0.1 s at a time on
/// `queue`, a serial queue off the real-time thread; the converter and `handle` run there.
/// Between runs the input is kept stopped, on its one device, so the next press starts in about
/// 0.1 s rather than after a second of silence (see `MicrophoneInput`).
///
/// **A device change reopens the microphone.** On 26 Nov 2026 AirPods connecting stopped the
/// old engine 0.1 s into a 100 s dictation and the whole of it reached the model as nothing.
/// The microphone that goes away or changes its rate is reopened, on the microphone
/// `MicrophoneDevices.captureDevice` picks then; a new system input reopens only when that
/// pick changes. `secondsSinceAudio` lets the controller notice a stall nothing announced.
///
/// **A microphone that won't start gets one more try** (5 Dec 2026). After AirPods
/// reconnected, every press failed with CoreAudio error 35 until a relaunch. A failed start
/// throws the input away, builds a new one on the devices as they are now, and tries once more.
///
/// **What the microphone sent is measured** (8 Dec 2026). Every run keeps its peak, its
/// average level and how long it ran as exact digital silence, so `report` can tell a mic that
/// sent nothing (a muted filter, AirPods mid-switch) from a person who said nothing, and the
/// log says which. Real microphones never reach -100 dBFS: a quiet room sits near -70.
final class AudioCapture: @unchecked Sendable {
    /// The microphone, open during a run and kept stopped between runs for the next one.
    private var input: MicrophoneInput?
    /// Where the microphone's chunks are converted and handed on, in order.
    private let queue = DispatchQueue(label: "com.grj.sigmaflow.capture", qos: .userInteractive)
    /// Touched on `queue`, or on the main thread while no input is open.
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
    /// What the microphone sent this run. Written on `queue`, read on the main thread.
    private let stats = Mutex(Stats())

    /// Called on `queue` with each converted buffer.
    private nonisolated(unsafe) var onBuffer: (@Sendable (AudioChunk) -> Void)?
    /// Called on `queue` with a 0…1 RMS level, for the HUD waveform.
    private nonisolated(unsafe) var onLevel: (@Sendable (Float) -> Void)?

    /// The microphone wouldn't start, even on a second try. Says so in words, for the overlay.
    struct StartFailure: LocalizedError {
        let underlying: any Error
        var errorDescription: String? {
            "The microphone didn\u{2019}t start. Hold the key again, or choose another microphone in Settings."
        }
    }

    /// Below this a buffer's loudest sample counts as digital silence: -100 dBFS.
    static let digitalSilence: Float = 1e-5
    /// Seconds of audio handed on at a time, as AVAudioEngine's taps did.
    private static let chunkSeconds = 0.1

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

        try openWithRetry(outputFormat: outputFormat)
        isRunning = true
    }

    /// Closes and opens the microphone again, keeping the run's callbacks. Called on a device
    /// change, and by the controller when no audio or only digital silence has arrived for a
    /// while. Every open is a new input unit; `fresh` is kept for the controller's wording
    /// (a voice filter macOS attached to the old one sent silence on 30 Nov 2026).
    func reopen(reason: String, fresh: Bool = false) {
        guard isRunning, let outputFormat else { return }
        guard reopens < Self.reopenLimit else {
            Log.audio.error("capture: not reopening again (\(reason, privacy: .public))")
            return
        }
        reopens += 1
        close(keeping: false)
        stats.withLock { $0.silentRun = 0 }
        do {
            try openWithRetry(outputFormat: outputFormat)
            Log.audio.notice("capture reopened: \(reason, privacy: .public)")
        } catch {
            Log.audio.error("capture: couldn't reopen (\(reason, privacy: .public)): \(error.localizedDescription)")
        }
    }

    func stop() {
        guard isRunning else { return }
        close(keeping: true)
        isRunning = false
        converter = nil
        onBuffer = nil
        onLevel = nil
        Log.audio.info("capture stopped")
    }

    /// Opens the microphone; a failure gets one more try on a new input unit.
    private func openWithRetry(outputFormat: AVAudioFormat) throws {
        do {
            try open(outputFormat: outputFormat)
        } catch {
            Log.audio.error("capture: start failed (\(error.localizedDescription, privacy: .public)), trying again")
            close(keeping: false)
            do {
                try open(outputFormat: outputFormat)
                Log.audio.info("capture: started on the second try")
            } catch {
                Log.audio.error("capture: second try failed too (\(error.localizedDescription, privacy: .public))")
                close(keeping: false)
                throw StartFailure(underlying: error)
            }
        }
    }

    /// Opens the microphone `MicrophoneDevices.captureDevice` picks now, builds the converter
    /// for its format, and starts it. Asked at every open, so AirPods connecting mid-run still
    /// leave the Mac's own mic in use.
    private func open(outputFormat: AVAudioFormat) throws {
        guard let device = MicrophoneDevices.captureDevice(chosen: inputDeviceUID) else {
            throw MicrophoneInput.Failure(message: "No microphone is connected.")
        }
        microphoneName = MicrophoneDevices.describe(device)
        let input: MicrophoneInput
        if let kept = self.input, kept.deviceID == device, kept.isReusable {
            input = kept
        } else {
            self.input = nil
            input = try MicrophoneInput(
                deviceID: device, chunkSeconds: Self.chunkSeconds, queue: queue
            ) { [weak self] buffer in
                self?.handle(buffer)
            }
            input.onDeviceChange = { [weak self, weak input] change in
                guard let self, let input, self.input === input else { return }
                self.deviceChanged(change, on: input)
            }
            self.input = input
        }
        let nativeFormat = input.format
        converter = nativeFormat == outputFormat
            ? nil
            : AVAudioConverter(from: nativeFormat, to: outputFormat)
        try input.start()
        lastAudio.withLock { $0 = Date() }
        Log.audio.info("capture started on \(self.microphoneName, privacy: .public): native \(nativeFormat.sampleRate)Hz → engine \(outputFormat.sampleRate)Hz")
    }

    /// Stops the microphone and waits for its last chunks to be handed on, so nothing from it
    /// runs after this returns. `keeping` holds on to the stopped input for the next run;
    /// otherwise the next open builds a new one.
    private func close(keeping: Bool) {
        input?.stop()
        if !keeping { input = nil }
        queue.sync {}
    }

    /// A new system input matters only if it changes which microphone this run should use.
    private func deviceChanged(_ change: MicrophoneInput.Change, on input: MicrophoneInput) {
        if change == .defaultInput,
           MicrophoneDevices.captureDevice(chosen: inputDeviceUID) == input.deviceID {
            return
        }
        reopen(reason: change.reason)
    }

    // MARK: - On `queue`

    /// `buffer` is the input's own copy, so it can be handed on as it is.
    private func handle(_ buffer: AVAudioPCMBuffer) {
        lastAudio.withLock { $0 = Date() }
        measure(buffer)
        onLevel?(Self.rms(of: buffer))

        guard let outputFormat else { return }

        guard let converter else {
            onBuffer?(AudioChunk(buffer: buffer))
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

    /// One-shot flag. Only touched on `queue` inside a synchronous call.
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
