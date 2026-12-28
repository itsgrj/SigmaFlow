import AVFoundation
import Observation

/// A meeting on the phone: a folder, laid out exactly as on the Mac
/// (`Meetings/2026/12 December/[ 21 Dec ] Mon 3.10 pm - 26 min/…m4a`), so sending one to
/// the Mac is moving a folder. The folder is the record: no database anywhere.
struct PhoneMeeting: Identifiable, Hashable {
    var folder: URL
    var audioURL: URL
    var date: Date
    var duration: Double

    var id: String { folder.path }
    var name: String { folder.lastPathComponent }
    var title: String? { MeetingNaming.title(in: name, date: date, duration: duration) }

    /// `21 Dec  Mon 3.10 pm`: the date, two spaces, the day and time, as Paper draws it.
    var stamp: String {
        let parts = MeetingNaming.parts(for: date, duration: duration)
        let day = parts.date.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        return "\(day)  \(parts.weekday) \(parts.time)"
    }

    var length: String { "\(MeetingNaming.minutes(duration)) min" }
}

@MainActor @Observable
final class PhoneLibrary {
    static let shared = PhoneLibrary()

    private(set) var meetings: [PhoneMeeting] = []

    /// Documents/Meetings: visible in the Files app under On My iPhone, SigmaFlow.
    let root: URL
    /// Where a recording grows until Stop. Out of the Files app's sight.
    let staging: URL

    private init() {
        let files = FileManager.default
        root = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meetings", isDirectory: true)
        staging = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Recording", isDirectory: true)
        reload()
    }

    /// Reads the folder again: every .m4a in a folder of its own is a meeting.
    func reload() {
        let files = FileManager.default
        guard let walker = files.enumerator(at: root, includingPropertiesForKeys: [.creationDateKey]) else {
            meetings = []
            return
        }
        var found: [PhoneMeeting] = []
        for case let url as URL in walker where url.pathExtension == "m4a" {
            let folder = url.deletingLastPathComponent()
            guard url.deletingPathExtension().lastPathComponent == folder.lastPathComponent else { continue }
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            found.append(PhoneMeeting(folder: folder, audioURL: url, date: date, duration: Self.duration(of: url)))
        }
        meetings = found.sorted { $0.date > $1.date }
    }

    /// Files a staged recording under its name, as the Mac's Stop does.
    @discardableResult
    func file(staged: URL, date: Date, seconds: Double) throws -> PhoneMeeting {
        let files = FileManager.default
        let month = root
            .appendingPathComponent(MeetingNaming.yearFolder(for: date), isDirectory: true)
            .appendingPathComponent(MeetingNaming.monthFolder(for: date), isDirectory: true)
        let base = MeetingNaming.name(for: date, duration: seconds)
        var name = base
        var copy = 2
        while files.fileExists(atPath: month.appendingPathComponent(name).path) {
            name = "\(base) \(copy)"
            copy += 1
        }
        let folder = month.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.appendingPathComponent("\(name).m4a")
        try files.moveItem(at: staged, to: audio)
        try? files.setAttributes([.creationDate: date], ofItemAtPath: audio.path)
        reload()
        return PhoneMeeting(folder: folder, audioURL: audio, date: date, duration: seconds)
    }

    private static func duration(of url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
