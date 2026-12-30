import Foundation
import Observation

/// The models SigmaFlow can transcribe with. One is active at a time.
///
/// Apple is built into macOS. The rest are open-weight models — downloaded once from
/// Hugging Face, stored under Application Support/FluidAudio/Models, run entirely on
/// this Mac. Curated on purpose: every entry has a distinct job.
enum SpeechModelID: String, CaseIterable, Sendable {
    case apple
    case parakeetV3
    case parakeetUnified
    case nemotron
    case parakeet110m
    case cohere
    case tinyASR

    var displayName: String {
        switch self {
        case .apple: "Apple"
        case .parakeetV3: "Parakeet V3"
        case .parakeetUnified: "Parakeet Unified EN"
        case .nemotron: "Nemotron Streaming 3.5"
        case .parakeet110m: "Parakeet 110M"
        case .cohere: "Cohere Transcribe"
        case .tinyASR: "TinyASR"
        }
    }

    /// The one-line role, in the app's voice.
    var blurb: String {
        switch self {
        case .apple:
            "Built into macOS. Nothing to download."
        case .parakeetV3:
            "Fast and accurate across European languages."
        case .parakeetUnified:
            "The most accurate English, punctuation included."
        case .nemotron:
            // Measured on FLEURS, 30 Dec 2026, 35 languages: under 20% WER in ar de en es fr
            // hi it ja nl pl pt ru tr uk vi zh. Not "100+ languages" or "detects the language":
            // Tamil, Telugu, Kannada, Malayalam, Bengali, Gujarati, Odia and Urdu came out in
            // Devanagari (106 to 132% WER), Persian, Thai, Indonesian and Malay were unusable,
            // and the first words go missing when speech starts with no silence before it.
            "Live text in English and the main European languages."
        case .parakeet110m:
            "Small and quick. Good when your Mac is short on space."
        case .cohere:
            "The most accurate. Slower, and a big download."
        case .tinyASR:
            // Measured 30 Dec 2026 (FLEURS and Indian sets, file mode, beam 4): the best of
            // SigmaFlow's engines in Hindi, Tamil, Bengali, Malayalam, Thai, Indonesian, Malay,
            // Persian, Urdu, Gujarati, Punjabi, Hebrew and Turkish, and it writes the English
            // words of Hindi-English and Tamil-English speech in English. Behind Parakeet in
            // English, so it isn't sold for English.
            "Best for Indian languages, Thai and Persian. English words stay in English."
        }
    }

    var languages: String {
        switch self {
        case .apple: "macOS system languages"
        case .parakeetV3: "25 languages"
        case .parakeetUnified: "English only"
        case .nemotron: "16 languages"
        case .parakeet110m: "English only"
        case .cohere: "14 languages"
        case .tinyASR: "73 languages"
        }
    }

    var sizeText: String {
        switch self {
        case .apple: "0 MB"
        case .parakeetV3: "456 MB"
        case .parakeetUnified: "697 MB"
        case .nemotron: "716 MB"
        case .parakeet110m: "160 MB"
        case .cohere: "1.6 GB"
        // On disk, unpacked: 35 to 50 MB a pack (30 to 40 MB to download), one pack per
        // language you use, plus a 2 MB voice detector once.
        case .tinyASR: "35 to 50 MB a language"
        }
    }

    /// Whether words appear in the overlay while you speak. Batch models resolve on
    /// release instead.
    var streamsLiveText: Bool {
        switch self {
        case .apple, .parakeetUnified, .nemotron, .tinyASR: true
        case .parakeetV3, .parakeet110m, .cohere: false
        }
    }

    /// How the text arrives, as the Models page says it.
    var deliveryText: String {
        streamsLiveText ? "Words appear while you talk" : "Words appear after you talk"
    }

    /// Which tab of the Models page a model sits on. A model never changes tabs.
    var isEnglishOnly: Bool {
        switch self {
        case .parakeetUnified, .parakeet110m: true
        case .apple, .parakeetV3, .nemotron, .cohere, .tinyASR: false
        }
    }

    /// Relative rating across this catalog, 1 to 5 blocks. Not a benchmark: a ranking that
    /// makes the trade-off between the rows legible at a glance.
    var accuracy: Int {
        switch self {
        case .apple: 3
        case .parakeetV3: 4
        case .parakeetUnified: 5
        case .nemotron: 4
        case .parakeet110m: 2
        case .cohere: 5
        case .tinyASR: 4
        }
    }

    /// Relative rating across this catalog, 1 to 5 blocks. Same caveat as `accuracy`.
    var speed: Int {
        switch self {
        case .apple: 5
        case .parakeetV3: 4
        case .parakeetUnified: 4
        case .nemotron: 4
        case .parakeet110m: 5
        case .cohere: 2
        case .tinyASR: 4
        }
    }

    /// Folder under Application Support/FluidAudio/Models where the files land.
    /// Matches FluidAudio's `Repo.folderName` (plus variant subpath where the repo
    /// ships variants) for each model. Nil for Apple, and for TinyASR, whose packs live under
    /// Application Support/SigmaFlow/Models/TinyASR (`TinyASRCatalog.folder`).
    var modelFolder: String? {
        switch self {
        case .apple, .tinyASR: nil
        case .parakeetV3: "parakeet-tdt-0.6b-v3"
        case .parakeetUnified: "parakeet-unified-en-0.6b"
        case .nemotron: "nemotron-multilingual/multilingual/\(NemotronModels.chunkMs)ms"
        case .parakeet110m: "parakeet-tdt-ctc-110m"
        case .cohere: "cohere-transcribe/q8"
        }
    }
}

/// Download state and disk truth for every model. The Models page reads this; the
/// download actions write it.
@MainActor
@Observable
final class ModelLibrary {
    static let shared = ModelLibrary()

    enum State: Equatable {
        case builtIn
        case notDownloaded
        case downloading(Double)
        case downloaded
        case failed(String)
    }

    private(set) var states: [SpeechModelID: State] = [:]
    private var downloads: [SpeechModelID: Task<Void, Never>] = [:]

    private init() {
        refresh()
    }

    /// Re-reads the disk. Cheap; call whenever the page appears.
    func refresh() {
        for model in SpeechModelID.allCases {
            if case .downloading = states[model] { continue }
            if model == .apple {
                states[model] = .builtIn
            } else {
                states[model] = Self.isOnDisk(model) ? .downloaded : .notDownloaded
            }
        }
    }

    func state(of model: SpeechModelID) -> State {
        states[model] ?? .notDownloaded
    }

    nonisolated static var modelsBaseDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// For TinyASR: the pack of the language the next dictation would use, and the voice
    /// detector. Another language's pack on disk doesn't count.
    nonisolated static func isOnDisk(_ model: SpeechModelID) -> Bool {
        if model == .tinyASR {
            guard let catalog = TinyASRCatalog.shared, let choice = TinyASRLanguage.current(catalog: catalog) else {
                return false
            }
            return TinyASRPacks.isReady(choice, catalog: catalog)
        }
        guard let folder = model.modelFolder else { return true }
        let dir = modelsBaseDirectory.appendingPathComponent(folder, isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return false
        }
        return contents.contains { $0.hasSuffix(".mlmodelc") }
    }

    /// Starts the download for one model and tracks its progress. For TinyASR, `tinyASR` names
    /// the language whose pack to fetch; nil is the one the next dictation would use.
    func download(_ model: SpeechModelID, tinyASR choice: TinyASRChoice? = nil) {
        guard model != .apple, state(of: model) != .downloaded else { return }
        if case .downloading = state(of: model) { return }
        states[model] = .downloading(0)

        let onProgress: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in
                if case .downloading = ModelLibrary.shared.state(of: model) {
                    ModelLibrary.shared.states[model] = .downloading(fraction)
                }
            }
        }

        downloads[model] = Task {
            do {
                try await SpeechModelStores.download(model, tinyASR: choice, onProgress: onProgress)
                guard !Task.isCancelled else { return }
                states[model] = .downloaded
            } catch {
                guard !Task.isCancelled else { return }
                Log.speech.error("Download failed for \(model.rawValue): \(error.localizedDescription)")
                states[model] = .failed("Download failed. Check your connection and try again.")
            }
            downloads[model] = nil
        }
    }

    /// The cross beside a progress line. Whatever landed so far is cleared so the row
    /// goes back to Download rather than counting a half-written folder as installed.
    func cancelDownload(_ model: SpeechModelID) {
        guard case .downloading = state(of: model) else { return }
        downloads[model]?.cancel()
        downloads[model] = nil
        // TinyASR puts a file in place only once it is whole and checked, so packs already
        // there stay: they belong to other languages, or are this one's finished half.
        if let folder = model.modelFolder {
            let dir = Self.modelsBaseDirectory.appendingPathComponent(folder, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        }
        states[model] = .notDownloaded
    }

    /// Removes a model's files from disk. The active model falls back to Apple first.
    /// TinyASR's every pack goes, whichever languages they are for.
    func delete(_ model: SpeechModelID) {
        let dir: URL
        if model == .tinyASR {
            dir = TinyASRCatalog.rootFolder
        } else {
            guard let folder = model.modelFolder else { return }
            dir = Self.modelsBaseDirectory.appendingPathComponent(folder, isDirectory: true)
        }
        if Settings.shared.activeModel == model {
            Settings.shared.activeModel = .apple
        }
        try? FileManager.default.removeItem(at: dir)
        states[model] = .notDownloaded
    }

    /// TinyASR's pack for `choice`, downloaded through `download(_:)` when it isn't here, so
    /// the Models page shows the progress while the first hold in a new language waits.
    func prepareTinyASR(_ choice: TinyASRChoice) async throws {
        guard let catalog = TinyASRCatalog.shared else { throw TinyASRPacks.Failure.noCatalog }
        if TinyASRPacks.isReady(choice, catalog: catalog) {
            if case .downloading = state(of: .tinyASR) {} else { states[.tinyASR] = .downloaded }
            return
        }
        // Twice at most: a download already running (started on the Models page) may be for
        // another language's pack; when it ends without this one, this one starts.
        for _ in 0..<2 where !TinyASRPacks.isReady(choice, catalog: catalog) {
            if downloads[.tinyASR] == nil {
                // A row reading Downloaded for another language's pack would block the download.
                states[.tinyASR] = .notDownloaded
                download(.tinyASR, tinyASR: choice)
            }
            await downloads[.tinyASR]?.value
        }
        guard TinyASRPacks.isReady(choice, catalog: catalog) else {
            throw TranscriptionError.modelInstallFailed("the language pack didn\u{2019}t download. Check your connection and try again.")
        }
    }
}
