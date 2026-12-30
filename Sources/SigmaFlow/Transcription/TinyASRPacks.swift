import CTinyASR
import CryptoKit
import Foundation

/// TinyASR's language packs: which one a language needs, where it lives, how it arrives.
///
/// Every pack is listed, pinned and hashed in `Vendor/TinyASR/models.json`, which the app
/// carries as `Contents/Resources/TinyASR/models.json`. A pack downloads from Hugging Face the
/// first time its language is needed, through `ModelLibrary` (so the Models page shows the
/// progress), into `Application Support/SigmaFlow/Models/TinyASR/<revision>/`, gunzipped, its
/// served and unpacked sha256 both checked. Only the pack for the chosen language comes, plus
/// the 2 MB voice detector every pack needs.

// MARK: - The catalog

struct TinyASRCatalog: Sendable {
    struct File: Decodable, Sendable {
        let file: String
        let size: Int
        let sha256: String
        let unpacked: String
        let unpackedSize: Int
        let unpackedSha256: String
        let kind: String
        let languages: [String]?
    }

    let revision: String
    let url: String
    let files: [File]
    let byLanguage: [String: [String]]

    private struct Manifest: Decodable {
        let revision: String
        let url: String
        let files: [File]
        let byLanguage: [String: [String]]
    }

    /// Nil only when the bundle lacks the file (a bare `swift build` binary).
    static let shared: TinyASRCatalog? = {
        guard let url = Bundle.main.url(forResource: "models", withExtension: "json", subdirectory: "TinyASR"),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let manifest = try? decoder.decode(Manifest.self, from: data) else { return nil }
        return TinyASRCatalog(
            revision: manifest.revision, url: manifest.url, files: manifest.files, byLanguage: manifest.byLanguage)
    }()

    func file(named unpacked: String) -> File? {
        files.first { $0.unpacked == unpacked }
    }

    var vad: File? { files.first { $0.kind == "vad" } }

    func downloadURL(_ file: File) -> URL? {
        URL(string: url.replacingOccurrences(of: "{revision}", with: revision)
            .replacingOccurrences(of: "{file}", with: file.file))
    }

    /// Where the unpacked files live. The revision is in the path, so a newer pin never
    /// mistakes an older pack with the same name for its own.
    var folder: URL {
        ModelFiles.root.appendingPathComponent("TinyASR/\(revision.prefix(12))", isDirectory: true)
    }

    /// The whole TinyASR folder, every revision: what Delete on the Models page removes.
    static var rootFolder: URL {
        ModelFiles.root.appendingPathComponent("TinyASR", isDirectory: true)
    }
}

// MARK: - The language

/// One recognition is one language (TinyASR never guesses). Which one is a stored setting,
/// `tinyASRLanguage`, holding a code from models.json's `by_language` ("ta", "hi", "hi-Deva",
/// "zh-Hans"). Until it is set, the first of the Mac's preferred languages TinyASR covers, else
/// English. The Language popup on the Models page writes it (only once a new language's pack
/// is here and checked); `defaults write com.grj.sigmaflow tinyASRLanguage -string ta` does
/// too. The next hold reads it.
struct TinyASRChoice: Sendable, Equatable {
    /// The code passed to the library, exactly as models.json spells it.
    let code: String
    /// The recognizer file it needs, e.g. "ta-te-kn-ml.tzf".
    let pack: String
}

enum TinyASRLanguage {
    static let settingKey = "tinyASRLanguage"

    /// When more than one pack has a language, the one that measured best (FLEURS, 100 clips,
    /// 30 Dec 2026): English 7.3% WER on en-ru-uk against 9.0 on en-es-it-pt; Bengali 13.9 on
    /// its own pack against 15.6 on the six-language one; Persian 11.4 on en-fa against 11.3
    /// on fa.tzf, at twice the speed.
    static let preferredPack = ["en": "en-ru-uk.tzf", "bn": "bn.tzf", "fa": "en-fa.tzf"]

    /// What the next dictation uses: the setting when it names a language TinyASR has,
    /// otherwise the automatic pick. Reads `UserDefaults` directly, so it runs off the main
    /// actor and follows a `defaults write` with no relaunch.
    static func current(catalog: TinyASRCatalog? = .shared) -> TinyASRChoice? {
        guard let catalog else { return nil }
        let stored = UserDefaults.standard.string(forKey: settingKey)
        return choice(setting: stored, preferred: Locale.preferredLanguages, catalog: catalog)
    }

    static func choice(setting: String?, preferred: [String], catalog: TinyASRCatalog) -> TinyASRChoice? {
        if let setting, let code = known(setting, catalog: catalog) {
            return choice(code: code, catalog: catalog)
        }
        let code = automatic(preferred: preferred, catalog: catalog) ?? "en"
        return choice(code: code, catalog: catalog)
    }

    static func choice(code: String, catalog: TinyASRCatalog) -> TinyASRChoice? {
        guard let code = known(code, catalog: catalog), let packs = catalog.byLanguage[code] else { return nil }
        let base = String(code.prefix { $0 != "-" && $0 != "_" })
        let pack = preferredPack[base].flatMap { packs.contains($0) ? $0 : nil } ?? packs[0]
        return TinyASRChoice(code: code, pack: pack)
    }

    /// The catalog's own spelling of a code, matched without regard to case.
    static func known(_ code: String, catalog: TinyASRCatalog) -> String? {
        let wanted = code.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        return catalog.byLanguage.keys.first { $0.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// The first of `preferred` (BCP 47 tags, most preferred first, as `Locale.preferredLanguages`
    /// gives them) TinyASR covers. Hindi and Marathi stay plain `hi` / `mr`, not `-Deva`: those
    /// write English words in English, which is how people mix them in when they dictate
    /// (Hindi-English 39.7% WER with `hi` against 76.6 with `hi-Deva`, which spells every
    /// English word in Devanagari). Arabic stays `ar`: a region says where someone lives, not
    /// which dialect they dictate in.
    static func automatic(preferred: [String], catalog: TinyASRCatalog) -> String? {
        for tag in preferred {
            if let code = code(forTag: tag), let known = known(code, catalog: catalog) { return known }
        }
        return nil
    }

    static func code(forTag tag: String) -> String? {
        let language = Locale.Language(identifier: tag)
        guard let base = language.languageCode?.identifier else { return nil }
        let script = language.script?.identifier
        let region = language.region?.identifier
        switch base {
        case "zh":
            return script == "Hant" || ["TW", "HK", "MO"].contains(region ?? "") ? "zh-Hant" : "zh-Hans"
        case "nb", "no": return "no-Bokmål"
        case "nn": return "no-Nynorsk"
        case "sr": return script == "Latn" ? "sr_latn" : "sr"
        case "uz": return script == "Cyrl" ? "uz-Cyrl" : "uz-Latn"
        case "ku": return "ku-Kurmanji"
        case "ckb": return "ku-Sorani"
        default: return base
        }
    }
}

// MARK: - The menu

/// One line of the Models page's Language menu: a catalog code and its name.
struct TinyASRMenuLanguage: Sendable, Hashable, Identifiable {
    let code: String
    let name: String
    var id: String { code }
}

extension TinyASRLanguage {
    /// Codes TinyASR serves that the menu leaves out, because they read as the same
    /// language twice: Arabic's eleven regional dialects (the menu has Arabic), Hindi and
    /// Marathi in Devanagari only (`hi-Deva`, `mr-Deva`: they spell English words in
    /// Devanagari, which is not how people mix them in), Japanese in kana only, and Uzbek's
    /// Latin-with-Russian variant. Each still works through `defaults write`.
    static func isHidden(_ code: String) -> Bool {
        code.hasPrefix("ar-") || ["hi-Deva", "mr-Deva", "ja-Hira", "ja-Kana", "uz-Latin-Russian"].contains(code)
    }

    /// Languages whose plain code writes the English words of mixed speech in English
    /// (measured 30 Dec 2026 for Hindi-English and Tamil-English; Marathi shares Hindi's
    /// pack and its plain-code rule). The menu names them "Hindi and English".
    static let mixesEnglish: Set<String> = ["hi", "mr", "ta"]

    /// Every language the menu offers, by name in the Mac's own language.
    static func menuLanguages(catalog: TinyASRCatalog, locale: Locale = .current) -> [TinyASRMenuLanguage] {
        catalog.byLanguage.keys
            .filter { !isHidden($0) }
            .map { TinyASRMenuLanguage(code: $0, name: name(of: $0, locale: locale)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A catalog code's name, from Locale: "Thai", "Chinese, Simplified", "Serbian (Latin)".
    /// models.json spells a few codes its own way; those are mapped to BCP 47 first.
    static func name(of code: String, locale: Locale = .current) -> String {
        let identifier = switch code {
        case "no-Bokmål": "nb"
        case "no-Nynorsk": "nn"
        case "sr_latn": "sr-Latn"
        case "ku-Kurmanji": "kmr"
        case "ku-Sorani": "ckb"
        default: code
        }
        let name = locale.localizedString(forIdentifier: identifier) ?? code
        guard mixesEnglish.contains(code), let english = locale.localizedString(forLanguageCode: "en") else { return name }
        return "\(name) and \(english)"
    }

    /// What Automatic means on this Mac right now.
    static func automaticCode(catalog: TinyASRCatalog) -> String {
        automatic(preferred: Locale.preferredLanguages, catalog: catalog) ?? "en"
    }
}

// MARK: - The files

enum TinyASRPacks {
    enum Failure: LocalizedError {
        case noCatalog
        case download(String)
        case checksum(String)
        case unpack(String)

        var errorDescription: String? {
            switch self {
            case .noCatalog: "This copy of SigmaFlow is missing its list of TinyASR languages."
            case .download(let file): "Couldn't download \(file)."
            case .checksum(let file): "\(file) arrived damaged."
            case .unpack(let file): "Couldn't unpack \(file)."
            }
        }
    }

    /// The files a choice needs, the voice detector first.
    static func files(for choice: TinyASRChoice, catalog: TinyASRCatalog) -> [TinyASRCatalog.File] {
        [catalog.vad, catalog.file(named: choice.pack)].compactMap { $0 }
    }

    static func path(_ file: TinyASRCatalog.File, catalog: TinyASRCatalog) -> URL {
        catalog.folder.appendingPathComponent(file.unpacked)
    }

    /// Present at its unpacked size. The hashes were checked when it arrived; a file of the
    /// right size that was damaged since makes `tinyasr_load_file` fail with its reason.
    static func isReady(_ file: TinyASRCatalog.File, catalog: TinyASRCatalog) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path(file, catalog: catalog).path)
        return (attributes?[.size] as? Int) == file.unpackedSize
    }

    static func isReady(_ choice: TinyASRChoice, catalog: TinyASRCatalog) -> Bool {
        let needed = files(for: choice, catalog: catalog)
        return needed.count == 2 && needed.allSatisfy { isReady($0, catalog: catalog) }
    }

    /// The bytes still to download for a choice: its pack and the voice detector, whichever
    /// are missing, as served (gzipped). What the Language menu and its button promise.
    static func downloadBytes(_ choice: TinyASRChoice, catalog: TinyASRCatalog) -> Int {
        files(for: choice, catalog: catalog).filter { !isReady($0, catalog: catalog) }.reduce(0) { $0 + $1.size }
    }

    /// A download size as the Models page writes it, whole megabytes: "34 MB".
    static func megabytes(_ bytes: Int) -> String {
        "\(max(1, Int((Double(bytes) / 1_000_000).rounded()))) MB"
    }

    /// The current language's pack and the voice detector, whatever is missing of them.
    /// `onProgress` gets 0 to 1 over the bytes still to come.
    static func download(
        _ choice: TinyASRChoice,
        catalog: TinyASRCatalog,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let missing = files(for: choice, catalog: catalog).filter { !isReady($0, catalog: catalog) }
        let total = Double(max(1, missing.reduce(0) { $0 + $1.size }))
        var done = 0
        try FileManager.default.createDirectory(at: catalog.folder, withIntermediateDirectories: true)
        for file in missing {
            guard let url = catalog.downloadURL(file) else { throw Failure.download(file.file) }
            let before = done
            let gz = try await fetch(url) { written in
                onProgress(min(1, Double(before + Int(written)) / total))
            }
            defer { try? FileManager.default.removeItem(at: gz) }
            try Task.checkCancellation()
            try install(gz: gz, as: file, catalog: catalog)
            done += file.size
            onProgress(min(1, Double(done) / total))
        }
    }

    /// Checks the .gz as served, unpacks it, checks the unpacked file, and only then puts it
    /// in place, so a half-written or damaged pack never sits under its real name.
    private static func install(gz: URL, as file: TinyASRCatalog.File, catalog: TinyASRCatalog) throws {
        let packed = try Data(contentsOf: gz, options: .alwaysMapped)
        guard packed.count == file.size, sha256(packed) == file.sha256 else { throw Failure.checksum(file.file) }
        let unpacked = try gunzip(packed, name: file.file)
        guard unpacked.count == file.unpackedSize, sha256(unpacked) == file.unpackedSha256 else {
            throw Failure.checksum(file.unpacked)
        }
        let target = path(file, catalog: catalog)
        let partial = target.appendingPathExtension("part")
        try unpacked.write(to: partial)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A gzip member (RFC 1952) to its contents. Foundation's `.zlib` is raw deflate, so the
    /// header and the 8-byte trailer are stepped over here; the hash check after it is what
    /// says the result is right.
    static func gunzip(_ data: Data, name: String) throws -> Data {
        let bytes = [UInt8](data.prefix(4))
        guard data.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw Failure.unpack(name) }
        let flags = bytes[3]
        var index = data.startIndex + 10
        func skipString() {
            while index < data.endIndex, data[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 0x04 != 0, index + 2 <= data.endIndex {
            index += 2 + (Int(data[index]) | Int(data[index + 1]) << 8)
        }
        if flags & 0x08 != 0 { skipString() }
        if flags & 0x10 != 0 { skipString() }
        if flags & 0x02 != 0 { index += 2 }
        let end = data.endIndex - 8
        guard index < end else { throw Failure.unpack(name) }
        do {
            return try (data.subdata(in: index..<end) as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw Failure.unpack(name)
        }
    }

    /// One file to a temporary place of our own, reporting bytes as they come. Cancelling the
    /// task cancels the transfer.
    private static func fetch(_ url: URL, onBytes: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let delegate = DownloadDelegate(onBytes: onBytes)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onBytes: @Sendable (Int64) -> Void
        private let lock = NSLock()
        private var pending: CheckedContinuation<URL, Error>?

        init(onBytes: @escaping @Sendable (Int64) -> Void) {
            self.onBytes = onBytes
        }

        var continuation: CheckedContinuation<URL, Error>? {
            get { lock.withLock { pending } }
            set { lock.withLock { pending = newValue } }
        }

        private func resume(_ result: Result<URL, Error>) {
            let continuation = lock.withLock {
                defer { pending = nil }
                return pending
            }
            continuation?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            onBytes(totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
                resume(.failure(Failure.download(downloadTask.originalRequest?.url?.lastPathComponent ?? "a language pack")))
                return
            }
            // The system deletes `location` when this returns, so it moves now.
            let kept = FileManager.default.temporaryDirectory
                .appendingPathComponent("tinyasr-\(UUID().uuidString).gz")
            do {
                try FileManager.default.moveItem(at: location, to: kept)
                resume(.success(kept))
            } catch {
                resume(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { resume(.failure(error)) }
        }
    }
}

// MARK: - The loaded model

/// One loaded pack. Read-only once loaded, so any number of sessions and file passes can use
/// it from any thread; each of those holds a reference, so the pack is freed only after the
/// last of them is done, even when the language changes in between.
final class TinyASRModels: @unchecked Sendable {
    let pointer: OpaquePointer
    /// The recognizer file, e.g. "ta-te-kn-ml.tzf". The language is chosen per recognition.
    let pack: String
    let threads: Int
    let loadSeconds: Double

    /// The performance cores, at most 4. A pass waits for its slowest piece, so efficiency
    /// cores only slow it; the header measured about 2x on files with 4 on an M5 Pro, and
    /// threads never change the text.
    static var defaultThreads: Int {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) != 0 || cores < 1 { cores = 1 }
        return Int(min(cores, 4))
    }

    init(choice: TinyASRChoice, catalog: TinyASRCatalog, threads: Int = TinyASRModels.defaultThreads) throws {
        guard let vad = catalog.vad, let pack = catalog.file(named: choice.pack) else { throw TinyASRPacks.Failure.noCatalog }
        let started = Date()
        var err = [CChar](repeating: 0, count: 512)
        guard let pointer = tinyasr_load_file(
            TinyASRPacks.path(pack, catalog: catalog).path,
            TinyASRPacks.path(vad, catalog: catalog).path,
            &err, err.count
        ) else {
            throw TranscriptionError.modelInstallFailed(TinyASRText.message(err))
        }
        tinyasr_set_threads(pointer, UInt32(threads))
        self.pointer = pointer
        self.pack = choice.pack
        self.threads = threads
        self.loadSeconds = Date().timeIntervalSince(started)
    }

    deinit {
        tinyasr_free(pointer)
    }
}

/// Keeps the pack in use loaded between dictations, and swaps it when the language moves to
/// another pack. Loading takes a fraction of a second; downloading is `ModelLibrary`'s.
actor TinyASRModelStore {
    static let shared = TinyASRModelStore()

    private var loaded: TinyASRModels?

    func models(for choice: TinyASRChoice) async throws -> TinyASRModels {
        if let loaded, loaded.pack == choice.pack { return loaded }
        return try await load(choice)
    }

    /// `--tinyasr-check --threads N`: a copy loaded with a thread count of its own.
    func replace(choice: TinyASRChoice, threads: Int) async throws -> TinyASRModels {
        guard let catalog = TinyASRCatalog.shared else { throw TinyASRPacks.Failure.noCatalog }
        let models = try await Task.detached(priority: .userInitiated) {
            try TinyASRModels(choice: choice, catalog: catalog, threads: threads)
        }.value
        loaded = models
        return models
    }

    private func load(_ choice: TinyASRChoice) async throws -> TinyASRModels {
        guard let catalog = TinyASRCatalog.shared else { throw TinyASRPacks.Failure.noCatalog }
        let models = try await Task.detached(priority: .userInitiated) {
            try TinyASRModels(choice: choice, catalog: catalog)
        }.value
        loaded = models
        Log.speech.info("TinyASR: loaded \(choice.pack, privacy: .public) in \(String(format: "%.2f", models.loadSeconds), privacy: .public) s")
        return models
    }
}
