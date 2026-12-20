import AudioToolbox
import AVFoundation
import Foundation

/// Records a meeting straight to a compressed file on disk.
///
/// The microphone is converted on the fly to 16 kHz mono float and written as AAC. That
/// rate is what every speech model downstream wants, and AAC at 32 kbps keeps a 45-minute
/// meeting near 11 MB rather than the 90 MB a WAV would take. Nothing is kept in memory:
/// the file is the recording, so a crash mid-meeting loses seconds, not the meeting.
///
/// The microphone is a `MicrophoneInput`, as in `AudioCapture` (20 Dec 2026: AVAudioEngine put
/// AirPods in call mode while it was idle, and for a moment at every start). Its chunks arrive
/// in order on `queue`, a serial queue off the real-time thread, where they are converted and
/// written; the state that touches sits behind `nonisolated(unsafe)` and is only mutated there,
/// or on the main thread while no input is open.
///
/// Also as in `AudioCapture` (5 Dec 2026): after AirPods reconnected every start could fail
/// with CoreAudio error 35. A failed start or reopen builds a new input and tries once more.
///
/// **Digital silence rebuilds the capture** (8 Dec 2026). On 30 Nov 2026 a voice filter macOS
/// attached to the mic sent -120 dB from 22 minutes into a meeting, and the remaining 70
/// minutes were lost. `silenceLimit` of exact digital silence (no real mic sends it) opens the
/// microphone again, and it follows `MicrophoneDevices.captureDevice` like dictation.
final class MeetingRecorder: @unchecked Sendable {
    static let sampleRate: Double = 16_000

    /// The microphone, open during a recording and kept stopped between them, as dictation's.
    private var input: MicrophoneInput?
    /// Where the microphone's chunks are converted and written, in order.
    private let queue = DispatchQueue(label: "com.grj.sigmaflow.meeting-capture", qos: .userInitiated)
    private nonisolated(unsafe) var converter: AVAudioConverter?
    private nonisolated(unsafe) var file: AVAudioFile?
    private nonisolated(unsafe) var framesWritten: AVAudioFramePosition = 0
    private nonisolated(unsafe) var onLevel: (@Sendable (Float) -> Void)?
    /// Every 16 kHz buffer as it is written, for a live transcript (live notes). Each call
    /// gets its own copy, so a muted or converted buffer is never shared.
    private nonisolated(unsafe) var onAudio: (@Sendable (AudioChunk) -> Void)?
    /// Paused: the microphone stays open, nothing is written or handed on. The file and the
    /// live transcript share one clock, the audio's, so a pause leaves no gap in either.
    nonisolated(unsafe) var isPaused = false
    /// Muted: silence is written in place of sound, so the clock runs on but nothing said is
    /// kept (live notes while you dictate).
    nonisolated(unsafe) var isMuted = false
    private var isRunning = false
    private(set) var fileURL: URL?
    /// The microphone picked in Settings, kept for reopening after a device change.
    private var inputDeviceUID: String?
    /// When the microphone last delivered a buffer. Only touched on the main thread while no
    /// input is open, and on `queue` otherwise.
    private nonisolated(unsafe) var lastAudioAt = Date.distantPast
    private var reopens = 0
    private static let reopenLimit = 20
    /// Silence written for a gap is capped, so a wrong clock can't write an hour of zeros.
    private static let longestGap: TimeInterval = 60
    /// Seconds of digital silence in a row, on `queue`.
    private nonisolated(unsafe) var silentRun: Double = 0
    /// A rebuild has been asked for and not yet run; `queue` asks once.
    private nonisolated(unsafe) var silenceRebuildAsked = false
    private static let silenceLimit: Double = 15

    /// Opens the microphone; a failure gets one more try on a new input.
    private func openWithRetry() throws {
        do {
            try open()
        } catch {
            Log.audio.error("meeting: start failed (\(error.localizedDescription, privacy: .public)), trying again")
            close(keeping: false)
            do {
                try open()
                Log.audio.info("meeting: started on the second try")
            } catch {
                Log.audio.error("meeting: second try failed too (\(error.localizedDescription, privacy: .public))")
                close(keeping: false)
                throw error
            }
        }
    }

    /// Stops the microphone and waits for its last chunks to be written, so nothing from it
    /// runs after this returns. `keeping` holds on to the stopped input for the next recording.
    private func close(keeping: Bool) {
        input?.stop()
        if !keeping { input = nil }
        queue.sync {}
    }

    static let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    /// The file every meeting's audio is written as: AAC, 32 kbps, 16 kHz, mono. A dropped
    /// recording is converted to exactly this too (`MeetingImport`).
    static let fileSettings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 32_000,
    ]

    /// Seconds of audio written so far. Safe to read from any thread for display purposes.
    var seconds: Double {
        Double(framesWritten) / Self.sampleRate
    }

    func start(
        to url: URL, inputDeviceUID: String?, onLevel: @escaping @Sendable (Float) -> Void,
        onAudio: (@Sendable (AudioChunk) -> Void)? = nil
    ) throws {
        guard !isRunning else { return }

        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(
            forWriting: url, settings: Self.fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.file = file
        self.fileURL = url
        self.framesWritten = 0
        self.onLevel = onLevel
        self.onAudio = onAudio
        self.isPaused = false
        self.isMuted = false
        self.inputDeviceUID = inputDeviceUID
        reopens = 0

        do {
            try openWithRetry()
        } catch {
            self.file = nil
            self.fileURL = nil
            self.onLevel = nil
            self.onAudio = nil
            throw error
        }
        isRunning = true
    }

    /// Opens the microphone again after a device change or a run of digital silence, and fills
    /// the time it was gone with silence, so the file keeps the meeting's clock: photo,
    /// screenshot and video times are all read against it.
    private func reopen(reason: String) {
        guard isRunning, let file else { return }
        guard reopens < Self.reopenLimit else {
            Log.audio.error("meeting: not reopening the microphone again")
            return
        }
        reopens += 1
        close(keeping: false)
        // No input is open now, so the file is this thread's until the next open.
        let gap = min(Date().timeIntervalSince(lastAudioAt), Self.longestGap)
        if !isPaused, gap > 0.05, lastAudioAt != .distantPast {
            writeSilence(seconds: gap, to: file)
        }
        do {
            try openWithRetry()
            Log.audio.notice("meeting: microphone reopened (\(reason, privacy: .public)), \(gap, format: .fixed(precision: 2))s filled")
        } catch {
            Log.audio.error("meeting: couldn't reopen the microphone: \(error.localizedDescription)")
        }
    }

    private func writeSilence(seconds: TimeInterval, to file: AVAudioFile) {
        let frames = AVAudioFrameCount(seconds * Self.sampleRate)
        guard frames > 0, let silence = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: frames) else {
            return
        }
        silence.frameLength = frames
        if let channel = silence.floatChannelData?[0] { channel.update(repeating: 0, count: Int(frames)) }
        write(silence, to: file)
    }

    private func open() throws {
        // No input is open while this runs, so `queue`'s counters are safe to reset.
        silentRun = 0
        silenceRebuildAsked = false
        guard let device = MicrophoneDevices.captureDevice(chosen: inputDeviceUID) else {
            throw MicrophoneInput.Failure(message: "No microphone is connected.")
        }
        Log.audio.notice("meeting: recording from \(MicrophoneDevices.describe(device), privacy: .public)")
        let input: MicrophoneInput
        if let kept = self.input, kept.deviceID == device, kept.isReusable {
            input = kept
        } else {
            self.input = nil
            input = try MicrophoneInput(deviceID: device, chunkSeconds: 0.1, queue: queue) { [weak self] buffer in
                self?.handle(buffer)
            }
            input.onDeviceChange = { [weak self, weak input] change in
                guard let self, let input, self.input === input else { return }
                // A new system input matters only if it changes which microphone to use.
                if change == .defaultInput,
                   MicrophoneDevices.captureDevice(chosen: self.inputDeviceUID) == input.deviceID {
                    return
                }
                self.reopen(reason: change.reason)
            }
            self.input = input
        }
        let native = input.format
        converter = native == Self.outputFormat ? nil : AVAudioConverter(from: native, to: Self.outputFormat)
        // A nil converter must mean "formats already match", never "couldn't convert":
        // writing a mismatched buffer into the file raises an ObjC exception no catch sees.
        if native != Self.outputFormat, converter == nil {
            throw NSError(domain: "MeetingRecorder", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Can't convert \(Int(native.sampleRate)) Hz input to 16 kHz.",
            ])
        }
        try input.start()
        lastAudioAt = Date()
        Log.audio.info("meeting recording started — native \(native.sampleRate)Hz → 16kHz AAC")
    }

    /// Stops and closes the file. Returns the URL and the duration written.
    @discardableResult
    func stop() -> (url: URL, seconds: Double)? {
        guard isRunning else { return nil }
        // Stops the microphone and writes its last chunks before the file closes.
        close(keeping: true)
        isRunning = false
        converter = nil
        onLevel = nil
        onAudio = nil
        // AVAudioFile has no explicit close; dropping the last reference flushes the encoder.
        let result = fileURL.map { ($0, seconds) }
        file = nil
        Log.audio.info("meeting recording stopped — \(self.seconds, format: .fixed(precision: 1))s")
        return result
    }

    // MARK: On `queue`

    private func handle(_ buffer: AVAudioPCMBuffer) {
        lastAudioAt = Date()
        guard !isPaused else {
            onLevel?(0)
            return
        }
        // Measured before muting: muted zeros are SigmaFlow's own, not a silent mic.
        watchForSilence(buffer)
        if isMuted, let channel = buffer.floatChannelData {
            for index in 0..<Int(buffer.format.channelCount) {
                channel[index].update(repeating: 0, count: Int(buffer.frameLength))
            }
        }
        onLevel?(Self.rms(of: buffer))
        guard let file else { return }

        guard let converter else {
            write(buffer, to: file)
            return
        }

        let ratio = Self.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: capacity) else {
            return
        }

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
            Log.audio.error("meeting: conversion failed: \(error.localizedDescription)")
            return
        }
        guard status != .error, converted.frameLength > 0 else { return }
        write(converted, to: file)
    }

    /// Counts unbroken digital silence and, past `silenceLimit`, asks the main thread once to
    /// open the microphone again. That happens there, with this queue drained.
    private func watchForSilence(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var peak: Float = 0
        for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channel[i])) }
        guard peak < AudioCapture.digitalSilence else {
            silentRun = 0
            return
        }
        silentRun += Double(buffer.frameLength) / buffer.format.sampleRate
        guard silentRun >= Self.silenceLimit, !silenceRebuildAsked else { return }
        silenceRebuildAsked = true
        let seconds = Int(silentRun)
        DispatchQueue.main.async { [weak self] in
            self?.reopen(reason: "only digital silence for \(seconds) s")
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) {
        do {
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
            if let onAudio, let copy = Self.copy(buffer) { onAudio(AudioChunk(buffer: copy)) }
        } catch {
            Log.audio.error("meeting: write failed: \(error.localizedDescription)")
        }
    }

    private final class Latch: @unchecked Sendable {
        private var fired = false
        func take() -> Bool {
            defer { fired = true }
            return fired
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let from = buffer.floatChannelData?[0], let to = copy.floatChannelData?[0]
        else { return nil }
        copy.frameLength = buffer.frameLength
        to.update(from: from, count: Int(buffer.frameLength))
        return copy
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
        let db = 20 * log10(max(rms, 1e-7))
        return max(0, min(1, (db + 50) / 50))
    }
}
