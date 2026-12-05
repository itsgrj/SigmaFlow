import FluidAudio
import Foundation

/// A line split in two by hand (Gokul, 3 Dec 2026; Paper Explorations, "Meeting transcript:
/// fix words, speakers, summary", 3 Split a line). The diarizer sometimes puts two people's
/// words in one row; the person opens the line, puts the cursor where the second voice
/// starts, and presses Split here. Moving the second half to its speaker is then the
/// speaker menu's job, as for any line.
///
/// The .md keeps a time per row, not per word, so the second half's time is found by
/// listening again: the row's stretch of the recording goes through Parakeet V3 (or
/// IndicConformer, for a line in Tamil letters), and the words heard are matched to the
/// line's. Until that answers, about a second, the row carries an estimate by its share of
/// the line's words; when nothing lines up, the estimate stays.
enum LineSplit {
    /// About 2.5 words a second, for a line with nothing after it to end it.
    private static let secondsPerWord = 0.4
    /// The stretch heard again starts this much before the row's time, which is rounded down
    /// to the second, and runs this much past where the next row starts.
    private static let leadIn = 0.5
    private static let runOn = 2.0
    /// Never more than this of the recording, from the row's time.
    private static let longest = 60.0
    /// Faster than anyone talks, about seven words a second: the floor for how long a
    /// half's words can have taken.
    private static let fastestWord = 0.15
    /// A match counts only this many words from the cut, or the line and what was heard
    /// went different ways and the estimate is safer.
    private static let nearCut = 3

    // MARK: Where the cursor cuts

    /// The two halves of `text` cut at `offset` (UTF-16, as the text field counts), or nil
    /// unless the cursor is between two words with words on both sides.
    static func halves(of text: String, at offset: Int) -> (first: String, second: String)? {
        guard let cut = boundary(in: text, at: offset) else { return nil }
        let first = text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        let second = text[cut...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return nil }
        return (first, second)
    }

    /// The cursor's place as a character position, when a space touches it on either side;
    /// inside a word it is no place to split.
    private static func boundary(in text: String, at offset: Int) -> String.Index? {
        var cut = text.startIndex
        var counted = 0
        while cut < text.endIndex, counted + text[cut].utf16.count <= offset {
            counted += text[cut].utf16.count
            cut = text.index(after: cut)
        }
        guard counted == offset, cut > text.startIndex, cut < text.endIndex else { return nil }
        let before = text[text.index(before: cut)], after = text[cut]
        return before.isWhitespace || after.isWhitespace ? cut : nil
    }

    // MARK: When the second half starts

    /// By the second half's share of the line's words, the line running from `start` to
    /// `next` (the next row's time) or, last, for as long as its words take to say.
    static func estimate(start: Double, next: Double?, first: String, second: String) -> Double {
        let before = words(first).count, total = before + words(second).count
        let end = min(next ?? .infinity, start + Double(total) * secondsPerWord)
        return start + max(0, end - start) * Double(before) / Double(max(1, total))
    }

    /// When the second half's first word was said, heard again; nil when the words heard
    /// don't line up with the line's near the cut.
    static func heardStart(audio: URL, start: Double, next: Double?, first: String, second: String) async -> Double? {
        let from = max(0, start - leadIn)
        let to = min(start + longest, max(next ?? start + longest, start + 1) + runOn)
        let samples: [Float]
        do {
            samples = try MeetingSamples(audio, measuring: false).samples(from: from, to: to)
        } catch {
            Log.meetings.error("split: couldn't read the audio: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard samples.count >= TamilSpeech.sampleRate else { return nil }

        var heard: [(word: String, start: Double)] = []
        do {
            if isTamil(first + " " + second) {
                // Never downloaded for a split: a Tamil line in a meeting already heard as
                // Tamil has the model, and without it the estimate does.
                guard TamilSpeech.isDownloaded else { return nil }
                try await TamilSpeech.shared.prepare { _ in }
                heard = try await TamilSpeech.shared.words(samples).map { ($0.text, from + $0.start) }
            } else {
                let manager = try await ParakeetModels.shared.manager(version: .v3)
                var state = try TdtDecoderState()
                let result = try await manager.transcribe(samples, decoderState: &state)
                heard = buildWordTimings(from: result.tokenTimings ?? []).map { ($0.word, from + $0.startTime) }
            }
        } catch {
            Log.meetings.error("split: couldn't hear the line again: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let line = words(first) + words(second)
        var time = align(line, cut: words(first).count, heard: heard)
        // Past where the next row starts is the same words said again later (a short half,
        // "use the screen", matched 7 s on in the 30 Nov meeting): the estimate is safer.
        if let found = time, let next, found > next + leadIn { time = nil }
        // Too early or too late to leave each half time to be said, even fast: a match in the
        // wrong place (a Tamil line heard at 2.9 s whose second half began at 30 s).
        if let found = time, found < start + Double(words(first).count) * fastestWord { time = nil }
        if let found = time, let next, found > next - Double(words(second).count) * fastestWord { time = nil }
        Log.meetings.notice("split: \(heard.count, privacy: .public) words heard, second half at \(time.map { String(format: "%.1f", $0) } ?? "none", privacy: .public)")
        return time
    }

    /// The time of line word `cut` in `heard`, by the longest run of words the two share in
    /// order. A word the model heard differently falls between its matched neighbours.
    static func align(_ line: [String], cut: Int, heard: [(word: String, start: Double)]) -> Double? {
        let a = line.map(plain), b = heard.map { plain($0.word) }
        guard !a.isEmpty, !b.isEmpty, cut < a.count else { return nil }
        // Longest common subsequence, then walked back into matched pairs.
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = !a[i].isEmpty && a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(i: Int, j: Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if !a[i].isEmpty, a[i] == b[j] {
                pairs.append((i, j)); i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        if let exact = pairs.first(where: { $0.i == cut }) { return heard[exact.j].start }
        let before = pairs.last { $0.i < cut }, after = pairs.first { $0.i > cut }
        if let before, cut - before.i <= nearCut {
            let guess = before.j + (cut - before.i)
            if guess < (after?.j ?? b.count) { return heard[guess].start }
        }
        if let after, after.i - cut <= nearCut {
            let guess = after.j - (after.i - cut)
            if guess > (before?.j ?? -1), guess >= 0 { return heard[guess].start }
            return heard[after.j].start
        }
        return nil
    }

    // MARK: Words

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Lower case, letters and digits only: "Pilot," and "pilot" are one word.
    private static func plain(_ word: String) -> String {
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    private static func isTamil(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0B80...0x0BFF).contains($0.value) }
    }
}
