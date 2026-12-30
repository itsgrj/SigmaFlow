import AVFoundation
import CTinyASR
import Foundation
import SigmaFlowDictionary

/// TinyASR (Telegram, Apache 2.0, `Vendor/TinyASR`): one small pack per language, run on the
/// CPU. Two passes over one hold:
///
/// - **Live**, while the key is held: a TinyASR session gets the audio and its partial words
///   go to the overlay (the first about 0.3 s after speech starts). It runs on its own queue
///   and may fall behind or be restarted; nothing typed depends on it.
/// - **Final**, on release: the whole hold in file mode, beam 4, with the Dictionary's words as
///   context. That text is what lands. File mode is TinyASR's full-context pass and the one
///   carrying the blank-skip patch (Vendor/TinyASR/README.md); the live session has neither
///   the patch nor the full context, and on conversational Tamil it was 20 points worse.
///
/// Audio is kept whole in `samples` before anything else touches it, so a slow live session
/// can never cost the final text a word.
actor TinyASREngine: TranscriptionEngine {
    struct Options: Sendable {
        /// Nil: the stored setting or the automatic pick (`TinyASRLanguage.current`).
        var choice: TinyASRChoice?
        /// Nil: the Dictionary's words, as Apple's engine gets them.
        var phrases: [String]?
        var live = true
        /// The library's low-CPU live mode (one end-of-sentence check per pause, on 10 s of
        /// audio). On by default: on a 180 s Tamil hold it used 0.9 of a core and 412 MB where
        /// the full mode used 1.4 cores and 756 MB and fell behind (237 of 355 words shown
        /// against 350); on read speech 0.75 of a core against 0.9, the same text shown.
        var liveLowCPU = true
        var beam: UInt32 = 4
    }

    private let options: Options
    private let choice: TinyASRChoice?
    private var samples: [Float] = []
    private var models: TinyASRModels?
    private var context: [String] = []
    private var live: TinyASRLive?
    private var continuation: AsyncThrowingStream<TranscriptionChunk, Error>.Continuation?
    private var finished = false

    /// What the last `finish()` measured, for `--tinyasr-check`.
    private(set) var lastFinal: TinyASRFile.Result?
    private(set) var liveStats: TinyASRLive.Stats?

    init(options: Options = Options()) {
        self.options = options
        // Read once per utterance, like every engine's setting.
        self.choice = options.choice ?? TinyASRLanguage.current()
    }

    func preferredInputFormat() async -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    }

    func start() async throws -> AsyncThrowingStream<TranscriptionChunk, Error> {
        samples.removeAll(keepingCapacity: true)
        let (stream, continuation) = AsyncThrowingStream<TranscriptionChunk, Error>.makeStream()
        self.continuation = continuation
        guard let choice else { throw TinyASRPacks.Failure.noCatalog }
        Log.speech.info("TinyASR: language \(choice.code, privacy: .public), pack \(choice.pack, privacy: .public)")

        // A pack not on this Mac yet arrives through the Models page's download, so its
        // progress shows there; the hold waits for it like any model's first load.
        try await ModelLibrary.shared.prepareTinyASR(choice)
        let models = try await TinyASRModelStore.shared.models(for: choice)
        self.models = models
        let phrases: [String]
        if let given = options.phrases {
            phrases = given
        } else {
            phrases = await MainActor.run { TinyASRText.phrases(from: DictionaryStore.shared.entries) }
        }
        context = TinyASRText.context(from: phrases)

        // Released (or abandoned) while the pack was loading: `finish()` already ran.
        guard !finished else { return stream }
        if options.live {
            live = TinyASRLive(
                models: models, choice: choice, context: context, lowCPU: options.liveLowCPU,
                continuation: continuation)
        }
        return stream
    }

    func feed(_ chunk: AudioChunk) async {
        let buffer = chunk.buffer
        guard !finished, buffer.frameLength > 0, let data = buffer.floatChannelData else { return }
        let pcm = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        samples.append(contentsOf: pcm)
        live?.push(pcm)
    }

    func finish() async {
        guard !finished else { return }
        finished = true
        // Silence the live pass first: a partial landing after the final would replace it.
        liveStats = live?.close()
        live = nil
        defer {
            continuation?.finish()
            continuation = nil
            samples.removeAll(keepingCapacity: true)
        }
        // Under 0.1 s is a tap, not speech.
        guard samples.count >= 1_600, let models, let choice else { return }
        do {
            let result = try await TinyASRFile.transcribe(
                samples, models: models, code: choice.code, beam: options.beam, context: context)
            lastFinal = result
            Log.speech.info("TinyASR: \(String(format: "%.1f", Double(self.samples.count) / 16_000), privacy: .public) s heard in \(Int(result.seconds * 1000), privacy: .public) ms")
            continuation?.yield(TranscriptionChunk(text: result.text, isFinal: true))
        } catch {
            Log.speech.error("TinyASR failed: \(error.localizedDescription)")
            continuation?.finish(throwing: error)
            continuation = nil
        }
    }
}

// MARK: - The final pass

enum TinyASRFile {
    struct Result: Sendable {
        let text: String
        let seconds: Double
    }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { "TinyASR couldn\u{2019}t start: \(reason)" }
    }

    private static let queue = DispatchQueue(label: "com.grj.sigmaflow.tinyasr.file", qos: .userInitiated)

    /// The whole hold in file mode. On its own queue, so the seconds a long hands-free run
    /// can take never sit on Swift's cooperative threads.
    static func transcribe(
        _ samples: [Float], models: TinyASRModels, code: String, beam: UInt32, context: [String]
    ) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Swift.Result {
                    try run(samples, models: models, code: code, beam: beam, context: context)
                })
            }
        }
    }

    static func run(_ samples: [Float], models: TinyASRModels, code: String, beam: UInt32, context: [String]) throws -> Result {
        let started = Date()
        var err = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models.pointer, code, beam, &err, err.count) else {
            throw Failure(reason: TinyASRText.message(err))
        }
        defer { tinyasr_file_free(file) }
        if !context.isEmpty {
            TinyASRText.withCStrings(context) { tinyasr_file_set_context_phrases(file, $0, $1, 0) }
        }
        var words: [TinyASRText.Word] = []
        func drain() {
            while let json = tinyasr_file_next(file) {
                words += TinyASRText.words(String(cString: json))
            }
        }
        // Ten seconds at a time, finished pieces taken after each, as TinyASR's own tool feeds.
        let step = 160_000
        samples.withUnsafeBufferPointer { all in
            var at = 0
            while at < all.count {
                let count = min(step, all.count - at)
                tinyasr_file_push(file, all.baseAddress! + at, count)
                at += count
                drain()
            }
        }
        tinyasr_file_finish(file)
        drain()
        let text = TinyASRText.tidy(TinyASRText.join(words), pack: models.pack)
        return Result(text: text, seconds: Date().timeIntervalSince(started))
    }
}

// MARK: - The live pass

/// The TinyASR session behind the overlay's live words. Everything about the session happens
/// on `queue`; `lock` guards only what `push` and `close` share with it.
///
/// Two guards, both from the 30 Dec 2026 measurements: on a 15 minute Tamil monologue one
/// session never closed a sentence, a single push stalled for 13.7 s and memory reached
/// 4.6 GB. So a session that falls behind (over 2 s of audio queued, or one push over 1 s)
/// is ended and a new one starts, and every session ends after 60 s of audio, sooner at a
/// pause once past 30 s. Words already shown stay as a fixed prefix. The final pass reads
/// the whole hold from `samples`, so none of this changes what is typed.
final class TinyASRLive: @unchecked Sendable {
    struct Stats: Sendable {
        var pushes = 0
        var pushSeconds = 0.0
        var slowestPush = 0.0
        var restarts = 0
        var dropped = 0
        var firstWordAt: Double?
    }

    private static let backlogLimit = 32_000      // 2 s at 16 kHz
    private static let slowPush = 1.0             // seconds
    private static let softLength = 15 * 16_000   // end at a pause past this
    private static let hardLength = 30 * 16_000

    private let queue = DispatchQueue(label: "com.grj.sigmaflow.tinyasr.live", qos: .userInitiated)
    private let models: TinyASRModels
    private let choice: TinyASRChoice
    private let context: [String]
    private let lowCPU: Bool
    private let continuation: AsyncThrowingStream<TranscriptionChunk, Error>.Continuation

    // Shared with `push` and `close`, under `lock`.
    private let lock = NSLock()
    private var isOpen = true
    private var backlog = 0
    private var skipped = false
    private var stats = Stats()

    // Only on `queue`.
    private var session: OpaquePointer?
    private var sessionSamples = 0
    private var heard = 0
    private var prefix = ""
    private var committed: [TinyASRText.Word] = []
    private var partial: [TinyASRText.Word] = []
    private var restartNext = false

    init(
        models: TinyASRModels, choice: TinyASRChoice, context: [String], lowCPU: Bool,
        continuation: AsyncThrowingStream<TranscriptionChunk, Error>.Continuation
    ) {
        self.models = models
        self.choice = choice
        self.context = context
        self.lowCPU = lowCPU
        self.continuation = continuation
    }

    func push(_ pcm: [Float]) {
        let accepted = lock.withLock { () -> Bool in
            guard isOpen else { return false }
            if backlog + pcm.count > Self.backlogLimit {
                skipped = true
                stats.dropped += pcm.count
                return false
            }
            backlog += pcm.count
            return true
        }
        guard accepted else { return }
        queue.async { self.run(pcm) }
    }

    /// No more words reach the overlay once this returns. The session is freed on its queue
    /// after whatever push is running.
    @discardableResult
    func close() -> Stats {
        let stats = lock.withLock {
            isOpen = false
            return self.stats
        }
        queue.async {
            if let session = self.session { tinyasr_session_free(session) }
            self.session = nil
        }
        return stats
    }

    private func run(_ pcm: [Float]) {
        let (open, wasSkipped) = lock.withLock { () -> (Bool, Bool) in
            backlog -= pcm.count
            defer { skipped = false }
            return (isOpen, skipped)
        }
        guard open else { return }

        if session != nil,
           wasSkipped || restartNext || sessionSamples >= Self.hardLength
            || (sessionSamples >= Self.softLength && partial.isEmpty) {
            restart()
        }
        if session == nil {
            var err = [CChar](repeating: 0, count: 512)
            session = tinyasr_session_new(models.pointer, choice.code, TinyASRLive.clock, 4, lowCPU ? 1 : 0, &err, err.count)
            guard let session else {
                Log.speech.error("TinyASR live: \(TinyASRText.message(err), privacy: .public)")
                return
            }
            if !context.isEmpty {
                TinyASRText.withCStrings(context) { tinyasr_session_set_context_phrases(session, $0, $1, 0) }
            }
            sessionSamples = 0
        }

        let started = Date()
        let json = pcm.withUnsafeBufferPointer { tinyasr_session_push(session, $0.baseAddress, $0.count) }
        let took = Date().timeIntervalSince(started)
        sessionSamples += pcm.count
        heard += pcm.count
        if took > Self.slowPush { restartNext = true }
        if let json { apply(String(cString: json)) }

        let text = TinyASRText.tidy(currentText, pack: choice.pack)
        lock.withLock {
            stats.pushes += 1
            stats.pushSeconds += took
            stats.slowestPush = max(stats.slowestPush, took)
            if stats.firstWordAt == nil, !text.isEmpty { stats.firstWordAt = Double(heard) / 16_000 }
            // Checked and yielded under the lock `close` takes, so no partial lands after it.
            guard isOpen else { return }
            continuation.yield(TranscriptionChunk(text: text, isFinal: false))
        }
    }

    private var currentText: String {
        let rest = TinyASRText.join(committed + partial)
        if prefix.isEmpty { return rest }
        return rest.isEmpty ? prefix : prefix + " " + rest
    }

    private func restart() {
        prefix = currentText
        committed = []
        partial = []
        restartNext = false
        if let session { tinyasr_session_free(session) }
        session = nil
        lock.withLock { stats.restarts += 1 }
    }

    private func apply(_ json: String) {
        for event in TinyASRText.events(json) {
            switch event.type {
            case "commit":
                committed += event.words ?? []
                partial = []
            case "replace":
                committed = event.words ?? []
                partial = []
            case "partial":
                partial = (event.open ?? []) + (event.tail ?? [])
            default:
                break
            }
        }
    }

    /// Monotonic seconds. The library times its re-decodes with it to keep them near a third
    /// of real time; without a clock every re-decode looks free and it runs as many as it can.
    private static let clock: @convention(c) () -> Double = {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}

// MARK: - Text

enum TinyASRText {
    struct Word: Decodable, Sendable {
        let text: String
        let join: Bool?
    }

    struct Event: Decodable {
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    /// A NUL-terminated error from the C API.
    static func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func words(_ json: String) -> [Word] {
        (try? JSONDecoder().decode([Word].self, from: Data(json.utf8))) ?? []
    }

    static func events(_ json: String) -> [Event] {
        (try? JSONDecoder().decode([Event].self, from: Data(json.utf8))) ?? []
    }

    /// Words with a space between, except where the library marks a word as joined to the
    /// one before (Chinese characters, Khmer syllables).
    static func join(_ words: [Word]) -> String {
        var text = ""
        for word in words {
            if !text.isEmpty, word.join != true, !text.hasSuffix("\n") { text += " " }
            text += word.text
        }
        return text
    }

    /// Two marks the packs write that nobody said, both measured on FLEURS (30 Dec 2026):
    /// the Tamil, Telugu, Kannada and Malayalam pack ends 84 to 97 of 100 sentences `.'`
    /// (some `.'.`), and Japanese ends 23 of 100 with `。.`. Only a quote right after a
    /// sentence end goes: an apostrophe inside an English word ("I'm") stays.
    static func tidy(_ text: String, pack: String) -> String {
        var text = text
        if pack == "ta-te-kn-ml.tzf" {
            text = text.replacingOccurrences(of: #"([.?!।])'+\.?"#, with: "$1", options: .regularExpression)
        }
        if pack == "ja.tzf" {
            text = text.replacingOccurrences(of: "。.", with: "。")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Dictionary's words as TinyASR's biasing phrases, most recent first (the order
    /// `DictionaryStore.biasPhrases` gives). The library uses the first 64, each only when it
    /// is 2 to 12 tokens of the language (a word the model writes as one token needs no help),
    /// and only at beam 2 or more, which the final pass is.
    static let contextLimit = 64

    static func context(from phrases: [String]) -> [String] {
        Array(phrases.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .prefix(contextLimit))
    }

    /// What `DictionaryCorrector.biasPhrases` gives Apple's engine (enabled entries, the
    /// spelling to write, each once, in the Dictionary's order, most recently useful first),
    /// but up to TinyASR's 64 rather than Apple's 40.
    static func phrases(from entries: [DictionaryEntry]) -> [String] {
        var seen = Set<String>()
        var phrases: [String] = []
        for entry in entries where entry.isEnabled {
            let phrase = entry.write.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, seen.insert(phrase.lowercased()).inserted else { continue }
            phrases.append(phrase)
            if phrases.count == contextLimit { break }
        }
        return phrases
    }

    /// `strings` as a C array of NUL-terminated copies, alive for `body` only.
    static func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>, Int) -> R) -> R {
        let copies = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let pointers = copies.map { UnsafePointer($0) }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!, $0.count) }
    }
}
