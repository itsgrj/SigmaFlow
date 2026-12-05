import Foundation
import FoundationModels

// Ask, in the browser's side panel (Gokul, 3 Dec 2026: "speak with any one of my meetings or
// conversations", like TwinMind's chat; Paper Explorations, "Browser extension: Ask, after
// version 1", Ask / Answer). A question about the recordings is answered by the AI model the
// Styles page picked, from the moments of the meetings and conversations that fit it best,
// and the answer names the moments it came from, each opening its transcript at that line.
//
//   ask.start  {question, history: [{q, a}]}: answered at once with {ok, ask, engine}, then
//              ask.part {ask, text} as the answer grows and a last one with done, the
//              moments it cited ({ref, kind, rid, title, date, t}) or an error.
//   ask.stop   {ask}: stop writing that answer.
//
// The moments: search's index by meaning when its model is loaded, the question's own words
// always, and the newest recordings when the question names none ("my last meeting"). Every
// recording that fits is given whole when the engine reads that much at once (Claude), and as
// the lines around its moments when it doesn't (Apple, about 6,000 characters).

@MainActor
final class RecordingsChat {
    static let shared = RecordingsChat()

    private var tasks: [String: Task<Void, Never>] = [:]
    private var count = 0

    private init() {}

    func start(question: String, history: [[String: Any]], connection: Int) -> [String: Any] {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return ["ok": false, "reason": "empty"] }
        let choice = Settings.shared.styleEngine
        count += 1
        let ask = "ask-\(count)"
        let earlier = history.compactMap { turn -> (String, String)? in
            guard let q = turn["q"] as? String, let a = turn["a"] as? String else { return nil }
            return (q, a)
        }.suffix(4)
        tasks[ask] = Task { @MainActor [weak self] in
            await self?.answer(ask: ask, question: question, earlier: Array(earlier), choice: choice, connection: connection)
            self?.tasks[ask] = nil
        }
        return ["ok": true, "ask": ask, "engine": choice.shortName]
    }

    func stop(_ ask: String) {
        tasks[ask]?.cancel()
        tasks[ask] = nil
    }

    // MARK: Answering

    private func send(_ ask: String, _ fields: [String: Any], to connection: Int) {
        var message = fields
        message["type"] = "ask.part"
        message["ask"] = ask
        BrowserBridge.shared.reply(message, to: connection)
    }

    private func answer(ask: String, question: String, earlier: [(String, String)], choice: StyleEngineChoice, connection: Int) async {
        let writer: AskWriter
        do {
            writer = try AskWriter(choice: choice)
        } catch {
            send(ask, ["done": true, "error": error.localizedDescription], to: connection)
            return
        }
        // What to look for: this question, and the one before it for a follow-up ("and Maya?").
        let lookFor = ([earlier.last?.0].compactMap { $0 } + [question]).joined(separator: " ")
        var window = writer.window
        var sources = AskSources()
        var last = ""
        while true {
            sources = await AskSources.find(lookFor, window: window, latinOnly: writer.isApple)
            guard !Task.isCancelled else { return }
            guard !sources.text.isEmpty else {
                send(ask, ["done": true, "text": "There are no meetings or conversations to look in yet."], to: connection)
                return
            }
            var sent = Date.distantPast
            do {
                for try await text in writer.stream(AskWriter.prompt(question, earlier: earlier, sources: sources)) {
                    guard !Task.isCancelled else { return }
                    last = text
                    // A dozen pieces a second is smooth to read and light on the port.
                    if Date().timeIntervalSince(sent) > 0.08 {
                        sent = Date()
                        send(ask, ["text": text], to: connection)
                    }
                }
                break
            } catch {
                guard !Task.isCancelled else { return }
                // Too much for the model at once (Tamil costs Apple's model far more than its
                // letters): half as much, until it fits.
                if AskWriter.isTooLong(error), last.isEmpty, window > 1_000 {
                    window /= 2
                    continue
                }
                send(ask, ["done": true, "text": last, "error": Self.reason(error, engine: choice.shortName)], to: connection)
                return
            }
        }
        guard !Task.isCancelled else { return }
        let text = last.trimmingCharacters(in: .whitespacesAndNewlines)
        send(ask, [
            "done": true,
            "text": text.isEmpty ? "\(choice.shortName) sent nothing back. Try again in a minute." : text,
            "moments": sources.cited(in: text),
        ], to: connection)
    }

    private static func reason(_ error: Error, engine: String) -> String {
        if case CloudTextError.http(_, let code, _) = error, code == 429 || code >= 500 {
            return "\(engine) couldn\u{2019}t answer just now. Try again in a minute."
        }
        if case CloudTextError.declined = error {
            return "Claude wouldn\u{2019}t answer this one."
        }
        return error.localizedDescription
    }
}

// MARK: - The moments a question is answered from

struct AskSources {
    struct Recording {
        let ref: String
        let kind: String
        let meeting: Meeting
    }

    var recordings: [Recording] = []
    /// The recordings as the model reads them: `R1`, its title and date, then its lines.
    var text = ""

    /// Most recordings a question is answered from.
    static let mostRecordings = 6

    /// Words too common to tell recordings apart.
    private static let common: Set<String> = [
        "the", "and", "for", "with", "that", "this", "what", "when", "where", "which", "who", "whom", "why", "how",
        "did", "does", "was", "were", "are", "is", "about", "from", "into", "our", "your", "you", "they", "them",
        "have", "has", "had", "say", "said", "tell", "me", "my", "we", "us", "any", "all", "there", "their",
        "meeting", "meetings", "conversation", "conversations", "recording", "recordings", "call", "calls",
        "last", "latest", "recent", "today", "yesterday", "week", "can", "could", "would", "should", "will",
        "talk", "talked", "discuss", "discussed", "get", "got", "out", "come", "came", "it's", "its", "not",
        "decide", "decided", "decision", "decisions", "agree", "agreed", "plan", "plans", "next", "steps",
        "action", "items", "mentioned", "asked", "happened", "summary", "summarize", "anything", "something",
    ]

    /// "My last meeting", "today's call": the newest recordings, whatever their words.
    static func asksForRecent(_ question: String) -> Bool {
        let lower = question.lowercased()
        return ["last", "latest", "recent", "today", "yesterday", "this morning", "this week", "just now", "earlier today"]
            .contains { lower.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { $0.count >= 3 && !common.contains($0) }
    }

    @MainActor
    /// `latinOnly` leaves out lines in another script: Apple's model refuses Tamil outright.
    static func find(_ question: String, window: Int, latinOnly: Bool = false) async -> AskSources {
        var all: [(kind: String, meeting: Meeting, folder: String)] = []
        for (kind, library) in [("meetings", MeetingLibrary.shared), ("conversations", MeetingLibrary.conversations)] {
            guard !library.isFolderMissing else { continue }
            library.reload()
            all += library.meetings.filter { !$0.lines.isEmpty }.map { (kind, $0, library.folderName) }
        }
        guard !all.isEmpty else { return AskSources() }

        // By meaning, where search's model is ready; the exact words always.
        var meaning: [String: [Int: Float]] = [:]
        if await SearchEncoder.shared.isWarm, let vector = try? await SearchEncoder.shared.query(question) {
            for folder in Set(all.map(\.folder)) {
                let meetings = all.filter { $0.folder == folder }.map(\.meeting)
                let hits = await SearchIndex.shared.search(question, vector: vector, meetings: meetings, folderName: folder, raw: true)
                for (id, hit) in hits {
                    for moment in hit.all where moment.kind == .line {
                        meaning[id, default: [:]][moment.row] = max(meaning[id]?[moment.row] ?? 0, moment.score)
                    }
                }
            }
        } else if SearchEncoder.isDownloaded {
            Task { await SearchEncoder.shared.warm() }
        }
        let wanted = Set(words(question))

        // Each line's score: its meaning, lifted for every asked word it holds. A recording's
        // is its three best lines, and its title's words.
        var scored: [(index: Int, score: Float, rows: [Int: Float])] = []
        for (index, entry) in all.enumerated() {
            var rows: [Int: Float] = [:]
            for (row, line) in entry.meeting.lines.enumerated() where !line.isScreenshot {
                let held = wanted.isEmpty ? 0 : Set(words(line.text)).intersection(wanted).count
                let score = (meaning[entry.meeting.id]?[row] ?? 0) + Float(held) * 0.12
                if score > 0.6 || held > 0 { rows[row] = score }
            }
            let title = Set(words(entry.meeting.title ?? "")).intersection(wanted).count
            let best = rows.values.sorted(by: >).prefix(3).reduce(0, +) + Float(title) * 0.5
            if best > 0 { scored.append((index, best, rows)) }
        }
        scored.sort { $0.score > $1.score }

        // Nothing fits, or the question asks for the newest ("what did we decide last time?"):
        // the newest recordings first, then what fits.
        var chosen = scored.prefix(mostRecordings).map { ($0.index, $0.rows) }
        if chosen.isEmpty || asksForRecent(question) {
            let newest = all.indices.sorted { all[$0].meeting.date > all[$1].meeting.date }.prefix(2)
            let rows = Dictionary(scored.map { ($0.index, $0.rows) }, uniquingKeysWith: { a, _ in a })
            chosen = newest.map { ($0, rows[$0] ?? [:]) } + chosen.filter { !newest.contains($0.0) }.prefix(2)
        }

        var sources = AskSources()
        var left = window
        for (number, (index, rows)) in chosen.enumerated() {
            let entry = all[index]
            let ref = "R\(number + 1)"
            let lines = entry.meeting.lines.enumerated().filter {
                !$0.element.isScreenshot && !(latinOnly && Self.isOtherScript($0.element.text))
            }
            func say(_ line: MeetingLine) -> String {
                "[\(MeetingNaming.clock(line.start))] \(line.speaker.map { "\($0): " } ?? "")\(line.text)"
            }
            let whole = lines.map { say($0.element) }.joined(separator: "\n")
            var body: String
            let share = left / max(1, min(2, chosen.count - number))
            if whole.count <= share {
                body = whole
            } else if rows.isEmpty {
                // Picked for being newest, with nothing that fits the words: its start and its
                // end, where a meeting says what it is about and where it ended up.
                let half = max(0, share / 2 - 100)
                body = String(whole.prefix(half)) + "\n…\n" + String(whole.suffix(half))
            } else {
                // The lines around its best moments, in the order they were said.
                var keep = Set<Int>()
                let budget = left / max(1, chosen.count - number)
                for (row, _) in rows.sorted(by: { $0.value > $1.value }) {
                    let around = Set((row - 2)...(row + 2))
                    let next = keep.union(around)
                    let size = lines.filter { next.contains($0.offset) }.reduce(0) { $0 + $1.element.text.count + 12 }
                    if size > budget, !keep.isEmpty { break }
                    keep = next
                }
                var out: [String] = []
                var previous = -2
                for (row, line) in lines where keep.contains(row) {
                    if row != previous + 1, !out.isEmpty { out.append("…") }
                    out.append(say(line))
                    previous = row
                }
                body = out.joined(separator: "\n")
            }
            if body.isEmpty { break }
            let kind = entry.kind == "meetings" ? "meeting" : "conversation in the room"
            let title = entry.meeting.title ?? "untitled"
            var head = "\(ref): \(title), a \(kind) on \(Self.day(entry.meeting.date))"
            if let summary = entry.meeting.summary, !summary.paragraph.isEmpty { head += "\nIts summary: \(summary.paragraph)" }
            let block = head + "\n" + body
            sources.text += (sources.text.isEmpty ? "" : "\n\n") + block
            sources.recordings.append(Recording(ref: ref, kind: entry.kind, meeting: entry.meeting))
            left -= block.count
            if left < 400 { break }
        }
        return sources
    }

    /// Mostly letters outside Latin (Tamil, as IndicConformer writes it).
    static func isOtherScript(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        return letters.filter { $0.value > 0x024F }.count * 3 > letters.count
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM yyyy, h.mm a"
        return formatter
    }()

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }

    /// The moments an answer cites, `[R2 12:02]`, in the order it cites them.
    func cited(in text: String) -> [[String: Any]] {
        // Several moments may share a bracket: [R1 12:02, R2 01:40].
        guard let brackets = try? NSRegularExpression(pattern: #"[\[(][^\[\]()]*R\d+[^\[\]()]*[\])]"#),
              let pattern = try? NSRegularExpression(pattern: #"(R\d+)[\s,:]*(\d{1,2}:\d{2}(?::\d{2})?)"#)
        else { return [] }
        let answer = brackets.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            .joined(separator: " ")
        var out: [[String: Any]] = []
        var seen = Set<String>()
        let range = NSRange(answer.startIndex..., in: answer)
        for match in pattern.matches(in: answer, range: range) {
            guard let refRange = Range(match.range(at: 1), in: answer), let timeRange = Range(match.range(at: 2), in: answer),
                  let recording = recordings.first(where: { $0.ref == String(answer[refRange]) }),
                  let time = MeetingNaming.parseClock(String(answer[timeRange]))
            else { continue }
            let key = "\(recording.ref) \(Int(time))"
            guard seen.insert(key).inserted else { continue }
            out.append([
                "ref": recording.ref, "kind": recording.kind, "rid": recording.meeting.id,
                "title": recording.meeting.title ?? recording.meeting.name,
                "date": recording.meeting.date.timeIntervalSince1970 * 1000, "t": time,
            ])
            if out.count == 8 { break }
        }
        return out
    }
}

// MARK: - The model

/// The model the Styles page picked, asked one question about the recordings.
struct AskWriter: Sendable {
    let backend: SummaryWriter.Backend
    /// Characters of recordings one question may carry.
    let window: Int

    init(choice: StyleEngineChoice) throws {
        switch choice {
        case .apple:
            backend = .apple
            window = 3_200
        case .claude:
            guard let key = Keychain.anthropicKey, !key.isEmpty else { throw CloudTextError.missingKey(.anthropic) }
            backend = .cloud(CloudCredentials(provider: .anthropic, apiKey: key))
            window = 200_000
        case .openRouter:
            guard let key = Keychain.openRouterKey, !key.isEmpty else { throw CloudTextError.missingKey(.openRouter) }
            backend = .cloud(CloudCredentials(provider: .openRouter, apiKey: key))
            window = 30_000
        case .local:
            guard let target = LocalModels.saved else { throw LocalModelError.noModel }
            backend = .cloud(.onThisMac(target))
            window = target.server.kind == .ollama ? 24_000 : 5_500
        }
    }

    static let system = """
        You answer questions about the user's own recorded meetings and conversations, from \
        the transcripts given. Each recording is marked R1, R2 and so on, and each line starts \
        with its time.

        Rules:
        - Answer from the transcripts only. When they don't say, say so in one sentence.
        - After every fact, put the recording and the time of the line it comes from, in \
        square brackets, like [R2 12:02]. Use the times exactly as written.
        - Call people exactly what the transcript calls them (a name, or Speaker 2). The \
        speaker labels can be wrong, so never guess who someone is.
        - Be short and plain: a few sentences, or a short list when there are several things. \
        No greeting, no preamble, no closing line.
        - Write in English.
        """

    var isApple: Bool {
        if case .apple = backend { return true }
        return false
    }

    /// The recordings, the chat so far and the question, as one message.
    static func prompt(_ question: String, earlier: [(String, String)], sources: AskSources) -> String {
        var user = "The recordings:\n\n" + sources.text
        if !earlier.isEmpty {
            user += "\n\nEarlier in this chat:\n" + earlier.map { "Q: \($0.0)\nA: \($0.1)" }.joined(separator: "\n\n")
        }
        return user + "\n\nThe question: \(question)"
    }

    /// The model was given more than it reads at once.
    static func isTooLong(_ error: Error) -> Bool {
        if let error = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = error { return true }
        if case CloudTextError.http(_, let code, _) = error, code == 413 { return true }
        return false
    }

    /// The answer so far, the whole of it each time.
    func stream(_ user: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch backend {
                    case .apple:
                        guard SystemLanguageModel.default.availability == .available else {
                            throw StyleError.appleModelUnavailable(FoundationModelFormatter.unavailableReason ?? "The on-device model is unavailable.")
                        }
                        let session = LanguageModelSession(instructions: Self.system)
                        let stream = session.streamResponse(to: user, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 600))
                        for try await snapshot in stream { continuation.yield(snapshot.content) }
                    case .cloud(let credentials):
                        var text = ""
                        let pieces = CloudTextClient.stream(
                            system: Self.system, user: user, jpeg: nil, maxTokens: 1_200, temperature: 0.2,
                            credentials: credentials,
                            timeout: credentials.provider == .local ? CloudTextClient.localTimeout : 120)
                        for try await piece in pieces {
                            text += piece
                            continuation.yield(ThinkingFilter.strip(text))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Checking it from the command line

/// `SigmaFlow --ask-check "QUESTION" [--engine apple|claude|openRouter|local]` answers the
/// question as the side panel's Ask would, from the real SigmaFlow folder: prints which
/// recordings it read and how much of them, the answer as it streams, and the moments it
/// cited, then quits. Nothing is written anywhere.
enum AskCheck {
    @MainActor
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--ask-check"), index + 1 < args.count else { return false }
        let question = args[index + 1]
        let choice = args.firstIndex(of: "--engine").flatMap { $0 + 1 < args.count ? StyleEngineChoice(rawValue: args[$0 + 1]) : nil }
            ?? Settings.shared.styleEngine
        Task { @MainActor in
            do {
                let started = Date()
                let writer = try AskWriter(choice: choice)
                MeetingLibrary.shared.locate()
                if SearchEncoder.isDownloaded { await SearchEncoder.shared.warm() }
                var window = writer.window
                var sources = AskSources()
                var last = ""
                while true {
                    sources = await AskSources.find(question, window: window, latinOnly: writer.isApple)
                    for recording in sources.recordings {
                        print("\(recording.ref)  \(recording.kind)  \(recording.meeting.title ?? recording.meeting.name)")
                    }
                    print("[\(sources.text.count) characters of transcript, \(String(format: "%.1f", Date().timeIntervalSince(started))) s]\n")
                    guard !sources.text.isEmpty else {
                        print("no recordings to read")
                        exit(1)
                    }
                    do {
                        for try await text in writer.stream(AskWriter.prompt(question, earlier: [], sources: sources)) { last = text }
                        break
                    } catch where AskWriter.isTooLong(error) && window > 1_000 {
                        window /= 2
                        print("[too long for the model, trying \(window) characters]")
                    }
                }
                print(last)
                print("")
                for moment in sources.cited(in: last) {
                    print("  \(moment["ref"] ?? "")  \(MeetingNaming.clock(moment["t"] as? Double ?? 0))  \(moment["title"] ?? "")")
                }
                print("[\(choice.shortName), \(String(format: "%.1f", Date().timeIntervalSince(started))) s]")
                exit(0)
            } catch {
                print("error: \(error.localizedDescription)")
                exit(1)
            }
        }
        return true
    }
}
