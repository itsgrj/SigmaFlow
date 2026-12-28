@preconcurrency import AVFoundation
import Observation

/// Records a meeting into the Mac's exact file format (`MeetingRecorder.fileSettings` on the
/// Mac: AAC 32 kbps at 16 kHz mono, about 15 MB an hour), so a recording sent to the Mac is
/// filed as it stands. Streams straight to the file, nothing buffered in memory.
///
/// Records into a staging folder and is moved into the meetings folder at Stop, as on the
/// Mac: the meetings folder never sees a growing file.
@MainActor @Observable
final class PhoneRecorder {
    enum State { case idle, recording, paused }

    nonisolated static let sampleRate: Double = 16_000
    nonisolated static let fileSettings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 32_000,
    ]

    private(set) var state: State = .idle
    /// Seconds written so far: the meeting's clock, which stops while paused.
    private(set) var seconds: Double = 0
    /// 0 to 1, for the meter.
    private(set) var level: Double = 0
    private(set) var startedAt: Date?

    nonisolated enum StartFailure: Error { case noPermission, micDidNotStart }

    private var engine: AVAudioEngine?
    private var writer: TapWriter?
    private var fileURL: URL?
    private var ticker: Timer?

    func start(into folder: URL) async throws {
        guard state == .idle else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw StartFailure.noPermission }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw StartFailure.micDidNotStart }

        let writer = try TapWriter(url: url, source: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(into: writer))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw StartFailure.micDidNotStart
        }

        self.engine = engine
        self.writer = writer
        self.fileURL = url
        startedAt = .now
        seconds = 0
        state = .recording
        ticker = Timer.scheduledTimer(withTimeInterval: DS.Motion.meterTick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func togglePause() {
        switch state {
        case .recording:
            writer?.paused = true
            state = .paused
        case .paused:
            writer?.paused = false
            state = .recording
        case .idle:
            break
        }
        tick()
    }

    /// The staged file, when the meeting started and how long it is.
    func stop() -> (url: URL, date: Date, seconds: Double)? {
        guard state != .idle, let engine, let writer, let fileURL, let startedAt else { return nil }
        ticker?.invalidate()
        ticker = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writer.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let result = (url: fileURL, date: startedAt, seconds: writer.seconds)
        self.engine = nil
        self.writer = nil
        self.fileURL = nil
        self.startedAt = nil
        state = .idle
        level = 0
        seconds = 0
        return result
    }

    /// Made outside the main actor on purpose: the tap runs on the audio thread, and a block
    /// written inside a main-actor method would carry that isolation and trap there.
    nonisolated private static func tap(into writer: TapWriter) -> AVAudioNodeTapBlock {
        { buffer, _ in writer.take(buffer) }
    }

    private func tick() {
        guard let writer else { return }
        seconds = writer.seconds
        level = state == .recording ? writer.level : 0
    }
}

/// The real-time side: the tap hands each buffer here, and a serial queue converts it to
/// 16 kHz mono and writes it, in order (one queue, never a task per buffer: the Mac learned
/// that word salad is what out-of-order audio sounds like).
nonisolated final class TapWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.grj.sigmaflow.phone.recorder")
    private let lock = NSLock()
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private var frames: AVAudioFramePosition = 0
    private var lastLevel: Double = 0
    private var isPaused = false

    init(url: URL, source: AVAudioFormat) throws {
        guard let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: PhoneRecorder.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw PhoneRecorder.StartFailure.micDidNotStart }
        self.target = target
        self.converter = converter
        file = try AVAudioFile(
            forWriting: url, settings: PhoneRecorder.fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    var seconds: Double { lock.withLock { Double(frames) / PhoneRecorder.sampleRate } }
    var level: Double { lock.withLock { lastLevel } }
    /// Paused, nothing is written: the file and the clock share one timeline with no gap.
    var paused: Bool {
        get { lock.withLock { isPaused } }
        set { lock.withLock { isPaused = newValue } }
    }

    /// On the audio thread: copy, then hand on.
    func take(_ buffer: AVAudioPCMBuffer) {
        guard !paused, let copy = Self.copy(buffer) else { return }
        let handed = Handed(buffer: copy)
        queue.async { self.write(handed.buffer) }
    }

    func finish() {
        queue.sync {}
        file.close()
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        let level = Self.meterLevel(buffer)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var handed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if handed {
                status.pointee = .noDataNow
                return nil
            }
            handed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }
        do {
            try file.write(from: out)
            lock.withLock {
                frames += AVAudioFramePosition(out.frameLength)
                lastLevel = level
            }
        } catch {
            // A full disk ends the writing; the meeting keeps what was written.
        }
    }

    /// A copy owned by nobody else, handed to the queue once.
    private struct Handed: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let from = buffer.floatChannelData, let to = copy.floatChannelData
        else { return nil }
        copy.frameLength = buffer.frameLength
        for channel in 0..<Int(buffer.format.channelCount) {
            to[channel].update(from: from[channel], count: Int(buffer.frameLength))
        }
        return copy
    }

    /// -50 dBFS and below is empty, -10 and above is full.
    private static func meterLevel(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        let db = 20 * log10(max(rms, 1e-7))
        return min(1, max(0, Double(db + 50) / 40))
    }
}

#if DEBUG && targetEnvironment(simulator)
/// A 440 Hz tone at the microphone's usual 48 kHz, through `TapWriter`: tests the
/// conversion, the file and the filing in the simulator, which has no reachable mic.
enum ToneCheck {
    static func write(seconds: Double, into folder: URL) -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let writer = try? TapWriter(url: url, source: format)
        else { return nil }
        let chunk: AVAudioFrameCount = 4800
        var phase = 0.0
        for _ in 0..<Int(seconds * 10) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let samples = buffer.floatChannelData?[0] else { return nil }
            buffer.frameLength = chunk
            for index in 0..<Int(chunk) {
                samples[index] = Float(sin(phase) * 0.3)
                phase += 2 * .pi * 440 / 48_000
            }
            writer.take(buffer)
        }
        writer.finish()
        return url
    }
}
#endif
