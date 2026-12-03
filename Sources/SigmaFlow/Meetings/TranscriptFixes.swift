import Foundation

/// A word changed by hand in one line of a transcript, and every other place it appears
/// (Gokul, 3 Dec 2026, Paper Explorations "Meeting transcript", 1C).
///
/// Nothing is changed by itself: "click" and "Cliq" sound the same and both come up in one
/// call, so the other places are listed with nothing ticked, and only the ticked ones change.
/// The Dictionary stays out of meetings for the same reason.
struct WordFix: Equatable {
    /// As it was heard, and as it was typed.
    let old: String
    let new: String
    var places: [Place]

    /// One more place the old word is, in a line of the transcript.
    struct Place: Hashable, Identifiable {
        let row: Int
        /// Where in the line's text, in UTF-16 units.
        let location: Int
        let length: Int
        var id: String { "\(row):\(location)" }
    }
}

enum TranscriptFixes {
    /// The longest a fixed word may run for its other places to be offered: a name or a
    /// product is one to three words; a longer change is a reworded line, not a word.
    static let maxWords = 3

    /// What one edit of a line changed, as whole words: "pilot" to "Pylot" in "… into pilot."
    /// to "… into Pylot.". Nil when nothing changed, or more than a word or two did.
    static func change(from old: String, to new: String) -> (old: String, new: String)? {
        let a = Array(old), b = Array(new)
        guard a != b else { return nil }
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        // Out to whole words: both sides share the prefix and the suffix, so they widen together.
        var start = prefix
        var endA = a.count - suffix
        var endB = b.count - suffix
        while start > 0, isWordCharacter(a[start - 1]) { start -= 1 }
        while endA < a.count, isWordCharacter(a[endA]) {
            endA += 1
            endB += 1
        }
        let was = String(a[start..<endA]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let now = String(b[start..<endB]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard was.contains(where: \.isLetter), !now.isEmpty, was != now,
              words(was) <= maxWords, words(now) <= maxWords else { return nil }
        return (was, now)
    }

    /// Every whole-word place `word` is in `lines`, ignoring case, in order.
    static func places(of word: String, in lines: [MeetingLine]) -> [WordFix.Place] {
        guard let pattern = try? NSRegularExpression(
            pattern: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: word))(?![\\p{L}\\p{N}])",
            options: [.caseInsensitive])
        else { return [] }
        var out: [WordFix.Place] = []
        for (row, line) in lines.enumerated() where !line.isScreenshot {
            let text = line.text as NSString
            for match in pattern.matches(in: line.text, range: NSRange(location: 0, length: text.length)) {
                out.append(WordFix.Place(row: row, location: match.range.location, length: match.range.length))
            }
        }
        return out
    }

    /// The ticked places changed to the new word, as rows for `MeetingLibrary.change`.
    static func apply(_ fix: WordFix, ticked: Set<WordFix.Place>, to lines: [MeetingLine]) -> [Int: MeetingLine] {
        var out: [Int: MeetingLine] = [:]
        for (row, places) in Dictionary(grouping: ticked, by: \.row) where lines.indices.contains(row) {
            var line = lines[row]
            let text = NSMutableString(string: line.text)
            // From the end, so the places before stay where they were.
            for place in places.sorted(by: { $0.location > $1.location })
            where place.location + place.length <= text.length {
                text.replaceCharacters(in: NSRange(location: place.location, length: place.length), with: fix.new)
            }
            line.text = text as String
            out[row] = line
        }
        return out
    }

    /// A few words either side of a place, for the list of places.
    static func context(of place: WordFix.Place, in lines: [MeetingLine]) -> (before: String, word: String, after: String) {
        guard lines.indices.contains(place.row) else { return ("", "", "") }
        let text = lines[place.row].text as NSString
        guard place.location + place.length <= text.length else { return ("", "", "") }
        let before = text.substring(to: place.location)
        let after = text.substring(from: place.location + place.length)
        let reach = 34
        var head = before
        if head.count > reach {
            let cut = String(head.suffix(reach))
            head = "\u{2026}" + (cut.firstIndex(where: \.isWhitespace).map { String(cut[$0...]) } ?? cut)
        }
        var tail = after
        if tail.count > reach {
            let cut = String(tail.prefix(reach))
            tail = (cut.lastIndex(where: \.isWhitespace).map { String(cut[..<$0]) } ?? cut) + "\u{2026}"
        }
        return (head, text.substring(with: NSRange(location: place.location, length: place.length)), tail)
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'" || character == "\u{2019}"
    }

    private static func words(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
