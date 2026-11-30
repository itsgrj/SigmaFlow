import SigmaFlowDictionary
import Foundation
import Observation

/// The dictionary, persisted as a plain text file you can edit by hand.
///
/// A text file rather than JSON, because the spec asks for something editable outside the UI
/// and JSON is only nominally that — quoting, escaping and a trailing-comma trap for anyone
/// adding a line in a hurry. The format is one entry per line:
///
/// ```
/// Anthropic
/// Vercel
/// cloud code -> Claude Code
/// # off: sigma flow -> SigmaFlow
/// ```
///
/// A bare line is a term. `X -> Y` is a correction. `#` starts a comment, and a disabled
/// entry is written as a `# off:` comment so it survives a round trip through the file
/// without silently disappearing.
///
/// The file is watched, so editing it in a text editor updates the UI live and vice versa.
@MainActor
@Observable
final class DictionaryStore {
    static let shared = DictionaryStore()

    private(set) var entries: [DictionaryEntry] = []

    /// Bumped whenever entries change, so the engine can rebuild its bias list lazily
    /// instead of on every transcription.
    private(set) var revision = 0

    private var watcher: DispatchSourceFileSystemObject?
    /// Set while we're writing, so our own save doesn't read back as an external edit.
    private var isSaving = false

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SigmaFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("dictionary.txt")
    }

    private init() {
        load()
        startWatching()
    }

    // MARK: - Editing

    func add(_ entry: DictionaryEntry) {
        entries.append(entry)
        save()
    }

    func update(_ entry: DictionaryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
        save()
    }

    func delete(_ entry: DictionaryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func delete(ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        save()
    }

    /// What Delete all learned took, each rule with the place it held, kept for
    /// `DS.Motion.undoHold` so Undo can put them back where they were, as on Meetings.
    private(set) var lastDeleted: Deleted?

    struct Deleted: Identifiable {
        let id = UUID()
        let removed: [(index: Int, entry: DictionaryEntry)]
    }

    /// Deletes these rules and offers Undo for `DS.Motion.undoHold`.
    func deleteUndoably(ids: Set<UUID>) {
        let removed = entries.enumerated()
            .filter { ids.contains($0.element.id) }
            .map { (index: $0.offset, entry: $0.element) }
        guard !removed.isEmpty else { return }
        delete(ids: ids)
        let deleted = Deleted(removed: removed)
        lastDeleted = deleted
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DS.Motion.undoHold))
            if lastDeleted?.id == deleted.id { lastDeleted = nil }
        }
    }

    /// Puts the last deleted rules back in their old places. One already back (the file
    /// edited by hand meanwhile, or learned again) is not added twice.
    func undoDelete() {
        guard let deleted = lastDeleted else { return }
        lastDeleted = nil
        let key = { (e: DictionaryEntry) in "\(e.hear.lowercased())\u{1F}\(e.write.lowercased())" }
        var present = Set(entries.map(key))
        for (index, entry) in deleted.removed where !present.contains(key(entry)) {
            entries.insert(entry, at: min(index, entries.count))
            present.insert(key(entry))
        }
        save()
    }

    /// Replaces everything, used by import.
    func replaceAll(_ new: [DictionaryEntry]) {
        entries = new
        save()
    }

    /// Adds anything not already here (matched on what it hears and writes), used by a
    /// merge import.
    /// - Returns: how many were added.
    func merge(_ incoming: [DictionaryEntry]) -> Int {
        let existing = Set(entries.map { "\($0.hear.lowercased())\u{1F}\($0.write.lowercased())" })
        let fresh = incoming.filter {
            !existing.contains("\($0.hear.lowercased())\u{1F}\($0.write.lowercased())")
        }
        guard !fresh.isEmpty else { return 0 }
        entries.append(contentsOf: fresh)
        save()
        return fresh.count
    }

    /// Case- and diacritic-insensitive search across both sides of an entry.
    func filtered(by query: String) -> [DictionaryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter {
            $0.write.localizedStandardContains(trimmed) || $0.hear.localizedStandardContains(trimmed)
        }
    }

    /// A corrector over the current entries. Rebuilt on demand — compiling a few dozen small
    /// regexes is cheap next to transcription, and caching it invites staleness.
    var corrector: DictionaryCorrector { DictionaryCorrector(entries: entries) }

    var biasPhrases: [String] { DictionaryCorrector.biasPhrases(from: entries) }

    // MARK: - Persistence

    private func load() {
        guard let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else {
            entries = []
            revision += 1
            return
        }
        entries = Self.parse(text)
        revision += 1
    }

    static func parse(_ text: String) -> [DictionaryEntry] {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { rawLine in
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }

            // A trailing `# learned YYYY-MM-DD` marks an entry the app wrote itself.
            var learnedOn: Date?
            if let marker = line.range(of: "# learned ", options: .backwards) {
                let stamp = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
                if let date = DictionaryEntry.dayFormatter.date(from: stamp) {
                    learnedOn = date
                    line = line[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
                    guard !line.isEmpty else { return nil }
                }
            }

            // `# off:` is a disabled entry; any other comment is just a comment.
            var isEnabled = true
            if line.hasPrefix("#") {
                let stripped = line.dropFirst().trimmingCharacters(in: .whitespaces)
                guard stripped.lowercased().hasPrefix("off:") else { return nil }
                line = stripped.dropFirst(4).trimmingCharacters(in: .whitespaces)
                isEnabled = false
                guard !line.isEmpty else { return nil }
            }

            if let arrow = line.range(of: "->") {
                let hear = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
                let write = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !hear.isEmpty, !write.isEmpty else { return nil }
                return DictionaryEntry(
                    kind: .correction, write: write, hear: hear, isEnabled: isEnabled, learnedOn: learnedOn
                )
            }

            return DictionaryEntry(kind: .term, write: line, isEnabled: isEnabled, learnedOn: learnedOn)
        }
    }

    private func save() {
        revision += 1
        isSaving = true
        defer { isSaving = false }

        let body = entries.map(\.fileLine).joined(separator: "\n")
        let text = Self.header + body + "\n"
        try? text.write(to: Self.fileURL, atomically: true, encoding: .utf8)
    }

    private static let header = """
        # SigmaFlow dictionary
        #
        #   Anthropic                 a term — the engine is told this word exists
        #   cloud code -> Claude Code a correction — when you hear X, write Y
        #   # off: some rule -> Rule  a disabled entry
        #
        # Edit this file directly if you like; the app picks up changes immediately.

        """

    // MARK: - External edits

    /// Watches the file so a hand edit shows up in the UI without a relaunch.
    ///
    /// Rearms after every event: an atomic write replaces the inode, so the descriptor we
    /// were watching is gone the moment the file changes — including when *we* save.
    private func startWatching() {
        watcher?.cancel()

        let descriptor = open(Self.fileURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !self.isSaving { self.load() }
            self.startWatching()
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()

        watcher = source
    }
}
