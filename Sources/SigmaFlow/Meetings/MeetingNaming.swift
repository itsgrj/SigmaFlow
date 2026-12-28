import Foundation

// Compiled into the Mac app and into the iPhone app (iOS/SigmaFlow iPhone.xcodeproj
// references this file directly), so a meeting recorded on either is named the same way.
// Foundation only: keep it free of AppKit, UIKit and the app's other types.

/// How everything in the Meetings folder is named. English month and day names on
/// purpose: a folder name is an address, and it must read the same on every Mac.
enum MeetingNaming {
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter
    }

    private static let dayFormatter = formatter("d MMM")
    private static let weekdayFormatter = formatter("EEE")
    private static let clockFormatter = formatter("h.mm a")
    private static let yearFormatter = formatter("yyyy")
    private static let monthFormatter = formatter("MM MMMM")
    private static let longDateFormatter = formatter("EEEE d MMMM yyyy, h.mm a")

    /// Whole minutes, never zero: a 40-second meeting is "1 min".
    static func minutes(_ seconds: Double) -> Int {
        max(1, Int((seconds / 60).rounded()))
    }

    /// `[ 13 Oct ] Tue 2.30 pm`, the name of a meeting still recording.
    static func stem(for date: Date) -> String {
        "[ \(dayFormatter.string(from: date)) ] \(weekdayFormatter.string(from: date)) \(clockFormatter.string(from: date))"
    }

    /// `[ 13 Oct ] Tue 2.30 pm - 48 min`, a finished meeting.
    static func name(for date: Date, duration: Double) -> String {
        "\(stem(for: date)) - \(minutes(duration)) min"
    }

    /// The four parts of a finished meeting's name, `[ 13 Oct ]`, `Tue`, `2.30 pm` and
    /// `48 min`, which the list draws in columns. Joined, they are `name(for:duration:)`.
    static func parts(for date: Date, duration: Double) -> (date: String, weekday: String, time: String, length: String) {
        ("[ \(dayFormatter.string(from: date)) ]", weekdayFormatter.string(from: date),
         clockFormatter.string(from: date), "\(minutes(duration)) min")
    }

    /// A renamed meeting keeps the full name and adds the title after it (Gokul, 3B).
    static func name(for date: Date, duration: Double, title: String?) -> String {
        let base = name(for: date, duration: duration)
        guard let title = title.map(sanitized), !title.isEmpty else { return base }
        return "\(base) - \(title)"
    }

    /// What follows the full name in a renamed meeting, or nil when it was never renamed
    /// (or was renamed in Finder into something else entirely).
    static func title(in folderName: String, date: Date, duration: Double) -> String? {
        let prefix = name(for: date, duration: duration) + " - "
        guard folderName.hasPrefix(prefix) else { return nil }
        let title = String(folderName.dropFirst(prefix.count))
        return title.isEmpty ? nil : title
    }

    /// `2026` and `10 October`: the two folders above every meeting. Twelve months at most
    /// inside a year, so the Meetings folder never turns into a wall.
    static func yearFolder(for date: Date) -> String { yearFormatter.string(from: date) }
    static func monthFolder(for date: Date) -> String { monthFormatter.string(from: date) }

    /// `Tuesday 13 October 2026, 2.30 pm`, the Date line inside the .md.
    static func longDate(_ date: Date) -> String { longDateFormatter.string(from: date) }
    static func parseLongDate(_ text: String) -> Date? { longDateFormatter.date(from: text) }

    /// `48 min`, `1 h 55 min`.
    static func length(_ seconds: Double) -> String {
        let total = minutes(seconds)
        return total >= 60 ? "\(total / 60) h \(total % 60) min" : "\(total) min"
    }

    /// The inverse of `length`, to the minute.
    static func parseLength(_ text: String) -> Double? {
        let parts = text.split(separator: " ").map(String.init)
        var minutes = 0
        var index = 0
        while index + 1 < parts.count {
            guard let value = Int(parts[index]) else { return nil }
            switch parts[index + 1] {
            case "h": minutes += value * 60
            case "min": minutes += value
            default: return nil
            }
            index += 2
        }
        return minutes > 0 ? Double(minutes * 60) : nil
    }

    /// `00:48` under an hour, `01:02:15` past it.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total >= 3600 {
            return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func parseClock(_ text: String) -> Double? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3, parts.count == text.split(separator: ":").count else { return nil }
        return Double(parts.reduce(0) { $0 * 60 + $1 })
    }

    /// `[ 16 Oct ] Fri 10.32 am - 00-30.jpg`: the meeting's start, then how far into it the
    /// photo was taken, `01-02-30` past an hour. Renaming the meeting changes none of them
    /// (docs/mockups/live-notes.html, 2B).
    static func photoName(stem: String, at seconds: Double) -> String {
        "\(stem) - \(clock(seconds).replacingOccurrences(of: ":", with: "-")).jpg"
    }

    /// The time a photo was taken, read back from its name.
    static func photoTime(_ fileName: String) -> Double? {
        guard let dash = fileName.range(of: " - ", options: .backwards) else { return nil }
        let stamp = fileName[dash.upperBound...].replacingOccurrences(of: ".jpg", with: "")
        return parseClock(stamp.replacingOccurrences(of: "-", with: ":"))
    }

    /// The label for a voice told apart by sound.
    static func speaker(_ number: Int) -> String { "Speaker \(number)" }

    /// A typed speaker name, made safe for the .md: no line breaks, and nothing that would
    /// end the bold label or the table cell early.
    static func speakerLabel(_ typed: String) -> String {
        typed.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isNumberedSpeaker(_ label: String) -> Bool {
        label.hasPrefix("Speaker ") && Int(label.dropFirst("Speaker ".count)) != nil
    }

    /// Finder forbids a colon and treats a slash as one; a leading dot would hide the folder.
    static func sanitized(_ title: String) -> String {
        var clean = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        return clean
    }
}
