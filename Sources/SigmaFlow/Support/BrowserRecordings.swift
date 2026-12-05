import AppKit
import Foundation

// Recording from the browser, and the recordings in the browser (Jay's ask, 30 Nov 2026;
// Paper Explorations, "Browser extension version 1"). The extension is a front end: every
// recording is SigmaFlow's own (MeetingSession, NotesSession), heard, filed and transcribed
// on this Mac exactly as one started from the app. What the extension adds:
//
//   - the question, in its side panel (the toolbar icon opens it), on a call tab: With video
//     or Audio only;
//   - the film of that one tab (Chrome's tab capture), sent here in pieces, so another tab
//     in front is never filmed (the open issue of 12 Nov 2026);
//   - the side panel's recording status and its lines as they are said, and Ask, questions
//     about the recordings (Support/RecordingsChat.swift);
//   - a tab with Meetings, Conversations and Dictations, read from the SigmaFlow folder.
//
// Everything rides the same native port as spelling and Autowrite (BrowserBridge). Files
// too big for it (sound, film, pictures) are read by the tab from `RecordingServer`.

/// The film of a browser tab, sent by the extension in pieces while a meeting records.
@MainActor
final class BrowserFilm {
    let film: URL
    let stills: URL
    /// When the meeting's sound started: the film is laid against it.
    let soundStarted: Date

    private var handle: FileHandle?
    private var filmStarted: Date?
    private var bytes = 0
    private var ended = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(film: URL, stills: URL, soundStarted: Date) {
        self.film = film
        self.stills = stills
        self.soundStarted = soundStarted
        try? FileManager.default.createDirectory(at: stills, withIntermediateDirectories: true)
    }

    /// The extension's recorder started, at `at` by the Mac's clock.
    func begin(at: Date) {
        guard handle == nil, !ended else { return }
        filmStarted = at
        FileManager.default.createFile(atPath: film.path, contents: nil)
        handle = FileHandle(forWritingAtPath: film.path)
    }

    func append(_ data: Data) {
        guard let handle, !ended else { return }
        do {
            try handle.write(contentsOf: data)
            bytes += data.count
        } catch {
            Log.meetings.error("browser film: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A still the extension kept, `seconds` into its film.
    func still(_ data: Data, at seconds: Double) {
        let time = seconds + offset
        let name = MeetingNaming.clock(time).replacingOccurrences(of: ":", with: "-") + ".jpg"
        try? data.write(to: stills.appendingPathComponent(name), options: .atomic)
    }

    /// The film's last piece is in.
    func end() {
        guard !ended else { return }
        ended = true
        try? handle?.close()
        handle = nil
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    private var offset: Double { max(0, (filmStarted ?? soundStarted).timeIntervalSince(soundStarted)) }

    /// Waits a moment for the last piece, then hands back the film and where it falls in the
    /// sound; nil when nothing arrived.
    func finish() async -> (url: URL, offset: Double)? {
        if !ended {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.end()
            }
            await withCheckedContinuation { waiting.append($0) }
        }
        guard bytes > 0 else {
            try? FileManager.default.removeItem(at: film)
            return nil
        }
        return (film, offset)
    }
}

@MainActor
final class BrowserRecordings {
    static let shared = BrowserRecordings()

    /// The tab film of the meeting started from the browser, kept past Stop: its last piece
    /// arrives after the meeting has let go of it.
    private var film: BrowserFilm?
    private var lastState: Data?
    private var lastLines: Data?
    private var loop: Task<Void, Never>?

    private init() {}

    func start() {
        guard loop == nil else { return }
        RecordingServer.shared.start()
        allowFolder()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.push()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    // MARK: Pushed to every browser

    /// The recording's status and its lines, sent whenever they change.
    private func push(force: Bool = false) {
        let bridge = BrowserBridge.shared
        guard bridge.hasPeers else { return }
        if let data = try? JSONSerialization.data(withJSONObject: state(), options: [.sortedKeys]),
           force || data != lastState {
            lastState = data
            bridge.broadcast(data)
        }
        if let data = try? JSONSerialization.data(withJSONObject: lines(), options: [.sortedKeys]),
           force || data != lastLines {
            lastLines = data
            bridge.broadcast(data)
        }
    }

    /// A browser said hello: it gets everything at once.
    func greet() {
        lastState = nil
        lastLines = nil
        push(force: true)
    }

    private func state() -> [String: Any] {
        let meeting = MeetingSession.shared
        let notes = NotesSession.shared
        var state: [String: Any] = ["type": "rec.state", "folderMissing": MeetingLibrary.shared.isFolderMissing]
        if meeting.isRecording {
            state["kind"] = "meeting"
            state["elapsed"] = Int(meeting.elapsed)
            state["paused"] = meeting.isPaused
            state["level"] = (Double(meeting.level) * 20).rounded() / 20
            state["filming"] = meeting.isFilming
            state["tabFilm"] = meeting.browserFilm != nil
            if let source = meeting.source { state["source"] = source }
        } else if notes.isOpen {
            state["kind"] = "notes"
            state["elapsed"] = Int(notes.elapsed)
            state["paused"] = notes.isPaused
            state["level"] = (Double(notes.level) * 20).rounded() / 20
            state["camera"] = notes.isCameraOn
            state["screens"] = notes.isScreensOn
            state["preparing"] = notes.isPreparing
        }
        if let error = meeting.lastError { state["error"] = error }
        // Who answers Ask in the side panel, and whether the question leaves this Mac.
        let engine = Settings.shared.styleEngine
        state["askEngine"] = engine.shortName
        state["askOnMac"] = engine == .apple || engine == .local
        return state
    }

    /// The last lines of what is being said, for the side panel.
    private func lines() -> [String: Any] {
        let meeting = MeetingSession.shared
        let notes = NotesSession.shared
        let source: [NoteLine] = meeting.isRecording ? meeting.liveLines : notes.isOpen ? notes.lines : []
        let photos = notes.isOpen ? notes.photos : []
        let shown = source.suffix(Self.linesShown)
        let rows: [[String: Any]] = shown.enumerated().map { index, line in
            var row: [String: Any] = ["t": Int(line.start), "text": line.text, "id": line.id]
            switch line.language {
            case .english: break
            case .tamilPending: row["tamil"] = "pending"; row["length"] = Int(line.length)
            case .tamil: row["tamil"] = "done"
            }
            // A photo belongs to the line being spoken when it was taken (NotesPanel's rule).
            let next = index + 1 < shown.count ? shown[shown.index(shown.startIndex, offsetBy: index + 1)].start : .infinity
            let mine = photos.filter { $0.time >= (index == 0 ? 0 : line.start) && $0.time < next }
            let addresses = mine.compactMap { RecordingServer.shared.address(for: $0.url) }
            if !addresses.isEmpty { row["photos"] = addresses }
            return row
        }
        // Screenshots are rows of their own on the card, placed by time in the panel too.
        let screens: [[String: Any]] = (notes.isOpen ? notes.screens : []).compactMap { screen in
            guard let address = RecordingServer.shared.address(for: screen.url) else { return nil }
            return ["t": screen.time, "src": address]
        }
        return ["type": "rec.lines", "lines": rows, "screens": screens]
    }

    private static let linesShown = 200

    // MARK: Asked by a browser

    func received(_ message: [String: Any], from connection: Int) {
        guard let type = message["type"] as? String else { return }
        let id = message["id"] as? String
        func reply(_ answer: [String: Any]) {
            guard let id else { return }
            var answer = answer
            answer["id"] = id
            BrowserBridge.shared.reply(answer, to: connection)
        }
        let meeting = MeetingSession.shared
        let notes = NotesSession.shared
        switch type {
        case "rec.state":
            reply(state().merging(["ok": true]) { $1 })
        case "meeting.start":
            let site = message["site"] as? String
            let tabFilm = message["tabFilm"] as? Bool ?? false
            let video = message["video"] as? Bool ?? false
            // A meeting in the room has no call; one on a call tab stops with the call.
            let call = message["call"] as? Bool == true ? CallWatcher.shared.current : nil
            meeting.start(for: call, video: tabFilm ? false : video, site: site, tabFilm: tabFilm, live: true)
            film = meeting.browserFilm
            reply(["ok": meeting.isRecording, "reason": meeting.lastError ?? (notes.isOpen ? "notes" : "")])
            push()
        case "meeting.stop":
            meeting.stop()
            reply(["ok": true])
            push()
        case "meeting.pause":
            meeting.togglePause()
            reply(["ok": true])
            push()
        case "notes.start":
            notes.start(showPanel: false)
            let micFailed = !notes.isOpen && notes.micFailed
            reply([
                "ok": notes.isOpen || (Permissions.hasMicrophone && !micFailed),
                "reason": meeting.isRecording ? "meeting" : (micFailed ? "mic" : ""),
            ])
            push()
        case "notes.stop":
            notes.stop()
            reply(["ok": true])
            push()
        case "notes.pause":
            notes.togglePause()
            reply(["ok": true])
        case "notes.camera":
            notes.toggleCamera()
            reply(["ok": true])
        case "notes.screens":
            notes.toggleScreens()
            reply(["ok": true])
        case "film.begin":
            if let ms = message["at"] as? Double { film?.begin(at: Date(timeIntervalSince1970: ms / 1000)) }
            reply(["ok": film != nil])
        case "film.chunk":
            if let text = message["data"] as? String, let data = Data(base64Encoded: text) {
                film?.append(data)
            }
        case "film.still":
            if let text = message["data"] as? String, let data = Data(base64Encoded: text),
               let seconds = message["t"] as? Double {
                film?.still(data, at: seconds)
            }
        case "film.end":
            film?.end()
            film = nil
        case "library.list":
            reply(list(kind: message["kind"] as? String, limit: message["limit"] as? Int))
        case "library.read":
            reply(read(kind: message["kind"] as? String, id: message["rid"] as? String))
        case "library.search":
            reply(search(kind: message["kind"] as? String, query: message["query"] as? String ?? ""))
        case "dictations.list":
            reply(dictations(limit: message["limit"] as? Int ?? 300))
        case "ask.start":
            reply(RecordingsChat.shared.start(
                question: message["question"] as? String ?? "",
                history: message["history"] as? [[String: Any]] ?? [], connection: connection))
        case "ask.stop":
            if let ask = message["ask"] as? String { RecordingsChat.shared.stop(ask) }
            reply(["ok": true])
        case "library.reveal":
            if let library = library(message["kind"] as? String), let rid = message["rid"] as? String,
               let found = library.meeting(rid) {
                NSWorkspace.shared.activateFileViewerSelecting([found.folder])
            }
            reply(["ok": true])
        default:
            if id != nil { reply(["ok": false, "reason": "unknown"]) }
        }
    }

    // MARK: The recordings

    private func library(_ kind: String?) -> MeetingLibrary? {
        switch kind {
        case "meetings": MeetingLibrary.shared
        case "conversations": MeetingLibrary.conversations
        default: nil
        }
    }

    private func allowFolder() {
        // The SigmaFlow folder, and the staging folder a recording's photos and screenshots
        // sit in until Stop, so the side panel shows them as the card does.
        var folders = [MeetingSession.stagingFolder]
        if let root = MeetingLibrary.shared.root { folders.append(root) }
        RecordingServer.shared.allow(folders)
    }

    private func summary(_ meeting: Meeting, in library: MeetingLibrary) -> [String: Any] {
        var row: [String: Any] = [
            "rid": meeting.id, "name": meeting.name,
            "date": meeting.date.timeIntervalSince1970 * 1000, "duration": Int(meeting.duration),
            "video": meeting.videoURL != nil, "transcript": meeting.hasTranscript,
        ]
        if let title = meeting.title { row["title"] = title }
        if let app = meeting.app { row["source"] = app }
        if let progress = library.progress[meeting.id] { row["progress"] = progress }
        if library.failures[meeting.id] != nil { row["failed"] = true }
        return row
    }

    private func list(kind: String?, limit: Int?) -> [String: Any] {
        guard let library = library(kind) else { return ["ok": false, "reason": "kind"] }
        guard !library.isFolderMissing else { return ["ok": false, "reason": "folder"] }
        library.reload()
        let sorted = library.meetings.sorted { $0.date > $1.date }
        let chosen = limit.map { Array(sorted.prefix($0)) } ?? sorted
        return ["ok": true, "items": chosen.map { summary($0, in: library) }]
    }

    private func read(kind: String?, id: String?) -> [String: Any] {
        guard let library = library(kind), let id, let meeting = library.meeting(id) else {
            return ["ok": false, "reason": "gone"]
        }
        allowFolder()
        let server = RecordingServer.shared
        var answer = summary(meeting, in: library)
        answer["ok"] = true
        answer["speakers"] = meeting.speakerLabels
        if let language = meeting.language { answer["language"] = language == .tamil ? "Tamil and English" : "English" }
        if let audio = meeting.audioURL, let address = server.address(for: audio) { answer["audio"] = address }
        if let video = meeting.videoURL, let address = server.address(for: video) { answer["videoURL"] = address }
        answer["path"] = meeting.folder.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        answer["lines"] = meeting.lines.map { line -> [String: Any] in
            var row: [String: Any] = ["t": line.start, "text": line.text]
            if let speaker = line.speaker { row["speaker"] = speaker }
            let photos = line.photos.compactMap { server.address(for: meeting.folder.appendingPathComponent($0)) }
            if !photos.isEmpty { row["photos"] = photos }
            let screens = line.screens.compactMap { server.address(for: meeting.folder.appendingPathComponent($0)) }
            if !screens.isEmpty { row["screens"] = screens }
            return row
        }
        return answer
    }

    /// The recordings whose title or words hold every word of `query`, with up to three of
    /// their lines that do. Exact words, as the app's search answers first.
    private func search(kind: String?, query: String) -> [String: Any] {
        guard let library = library(kind) else { return ["ok": false, "reason": "kind"] }
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return ["ok": true, "items": []] }
        func holds(_ text: String) -> Bool {
            let lower = text.lowercased()
            return words.allSatisfy { lower.contains($0) }
        }
        let found = library.meetings.sorted { $0.date > $1.date }.compactMap { meeting -> [String: Any]? in
            let lines = meeting.lines.filter { holds($0.text) }
            guard holds(meeting.name) || !lines.isEmpty || holds(meeting.spokenText) else { return nil }
            var row = summary(meeting, in: library)
            row["moments"] = lines.prefix(3).map { ["t": $0.start, "text": $0.text] }
            row["more"] = max(0, lines.count - 3)
            return row
        }
        return ["ok": true, "items": found]
    }

    private func dictations(limit: Int) -> [String: Any] {
        RunStore.shared.reload()
        let runs = RunStore.shared.runs.sorted { $0.date > $1.date }.prefix(limit)
        return ["ok": true, "items": runs.map { ["rid": $0.id.uuidString, "date": $0.date.timeIntervalSince1970 * 1000, "text": $0.text] }]
    }

    // MARK: Calls

    /// A call began in a browser with the extension: whether to record it at once (its site
    /// is set to Always record), ask on the desktop card as usual, or say nothing here (the
    /// popup's Ask to record calls in this browser is off).
    enum CallAnswer { case record(site: String?), ask, quiet }

    func answer(for call: CallWatcher.Call) async -> CallAnswer {
        guard let bundle = call.browser, let browser = BrowserBridge.shared.connectedBrowser(bundleID: bundle),
              let reply = await BrowserBridge.shared.askCall(browser)
        else { return .ask }
        if reply["always"] as? Bool == true { return .record(site: reply["site"] as? String) }
        if reply["ask"] as? Bool == false { return .quiet }
        return .ask
    }
}
