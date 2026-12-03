import Foundation
import FoundationModels
import Observation

/// A meeting's summary (Gokul, 3 Dec 2026; Paper Explorations, "Meeting transcript", 4B, and
/// on a filmed meeting 4A): a sentence or two, then what was decided, what is to be done and
/// what is worth knowing, each point with the time of the line it came from. Written only when
/// Summarize is pressed, by the AI model picked on the Styles page, and kept in the meeting's
/// .md above the transcript, so the folder stays the record and any Markdown app shows it.
struct MeetingSummary: Hashable, Sendable {
    struct Point: Hashable, Sendable {
        var text: String
        /// Seconds into the recording, from the point's `[mm:ss]`.
        var time: Double?
    }

    struct Group: Hashable, Sendable {
        var title: String
        var points: [Point]
    }

    var paragraph: String
    var groups: [Group]
    /// Who wrote it: "Claude", "Apple Intelligence", the model's name.
    var engine: String?

    var isEmpty: Bool { paragraph.isEmpty && groups.allSatisfy(\.points.isEmpty) }

    /// The three groups, in this order, as the model is asked for them and as the .md has them.
    static let titles = ["Decided", "To do", "Worth knowing"]

    // MARK: In the .md

    /// `## Summary`, the paragraph, a `### ` heading per group with `- point [mm:ss]` under it,
    /// and `Written by Claude.` last.
    var markdown: String {
        var out = "## Summary\n\n"
        if !paragraph.isEmpty { out += paragraph + "\n\n" }
        for group in groups where !group.points.isEmpty {
            out += "### \(group.title)\n\n"
            for point in group.points {
                out += "- \(point.text)" + (point.time.map { " [\(MeetingNaming.clock($0))]" } ?? "") + "\n"
            }
            out += "\n"
        }
        if let engine { out += "Written by \(engine).\n\n" }
        return out
    }

    /// The summary in a transcript's text, if it has one: from `## Summary` to the table.
    static func inFile(_ text: String) -> MeetingSummary? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Summary" }) else { return nil }
        var summary = MeetingSummary(paragraph: "", groups: [], engine: nil)
        var paragraph: [String] = []
        for raw in lines[(start + 1)...] {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("| ") || line.hasPrefix("## ") { break }
            if line.hasPrefix("### ") {
                summary.groups.append(Group(title: String(line.dropFirst(4)), points: []))
            } else if line.hasPrefix("- "), !summary.groups.isEmpty {
                summary.groups[summary.groups.count - 1].points.append(point(String(line.dropFirst(2))))
            } else if line.hasPrefix("Written by "), line.hasSuffix(".") {
                summary.engine = String(line.dropFirst("Written by ".count).dropLast())
            } else if !line.isEmpty, summary.groups.isEmpty {
                paragraph.append(line)
            }
        }
        summary.paragraph = paragraph.joined(separator: " ")
        return summary.isEmpty ? nil : summary
    }

    /// The transcript's text with this summary in place of the one it had, above the table;
    /// nil takes it out. Every other byte stays.
    static func setting(_ summary: MeetingSummary?, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Summary" }) {
            var end = start + 1
            while end < lines.count {
                let line = lines[end].trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("| ") || line.hasPrefix("## ") { break }
                end += 1
            }
            lines.removeSubrange(start..<end)
        }
        guard let summary else { return lines.joined(separator: "\n") }
        let block = summary.markdown.components(separatedBy: "\n").dropLast()
        if let table = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("| Time |") }) {
            lines.insert(contentsOf: block, at: table)
        } else {
            lines.append("")
            lines.append(contentsOf: block)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: From the model

    /// What the model wrote, as far as it has got: `SUMMARY:` then `DECIDED:`, `TO DO:` and
    /// `WORTH KNOWING:` with `- point [mm:ss]` lines. Read as it streams, so a half-written
    /// answer shows what it has. Apple's model puts it all on one line with `(02:21)` times
    /// (tested 3 Dec 2026), so headings anywhere start a group, round brackets count, and a
    /// group's line without dashes is cut into points at each time.
    static func fromModel(_ text: String, duration: Double) -> MeetingSummary {
        var normalized = text.replacingOccurrences(
            of: "\\((\\d{1,2}:\\d{2}(?::\\d{2})?)\\)", with: "[$1]", options: .regularExpression)
        normalized = normalized.replacingOccurrences(
            of: "(?i)\\*{0,2}#*\\s*(summary|decided|to do|worth knowing)\\s*\\*{0,2}\\s*:\\s*\\*{0,2}",
            with: "\n$1:\n", options: .regularExpression)
        var summary = MeetingSummary(paragraph: "", groups: [], engine: nil)
        var paragraph: [String] = []
        var group: Int?
        for raw in normalized.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let heading = line.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "*#: "))
            if heading == "SUMMARY", line.hasSuffix(":") {
                group = nil
                continue
            }
            if line.hasSuffix(":"), let index = titles.firstIndex(where: { $0.uppercased() == heading }) {
                group = index
                while summary.groups.count <= index { summary.groups.append(Group(title: titles[summary.groups.count], points: [])) }
                continue
            }
            guard !line.isEmpty else { continue }
            guard let group else {
                paragraph.append(line)
                continue
            }
            let isBullet = line.hasPrefix("-") || line.hasPrefix("*") || line.hasPrefix("\u{2022}")
            let body = isBullet ? String(line.dropFirst()).trimmingCharacters(in: .whitespaces) : line
            for var point in isBullet ? [point(body)] : points(inRunningText: body) {
                if let time = point.time, time > duration + 1 { point.time = nil }
                if !point.text.isEmpty { summary.groups[group].points.append(point) }
            }
        }
        summary.paragraph = paragraph.joined(separator: " ")
        return summary
    }

    /// `First thing. [00:12] Second thing. [01:40]` as two points.
    private static func points(inRunningText text: String) -> [Point] {
        guard let pattern = try? NSRegularExpression(pattern: "(.+?)\\[(\\d{1,2}:\\d{2}(?::\\d{2})?)\\]\\.?") else { return [point(text)] }
        let whole = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: whole.length))
        guard !matches.isEmpty else { return [point(text)] }
        var out = matches.map { match in
            Point(
                text: whole.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ";,"))),
                time: MeetingNaming.parseClock(whole.substring(with: match.range(at: 2))))
        }
        if let last = matches.last {
            let rest = whole.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { out.append(point(rest)) }
        }
        return out
    }

    /// `A two-week pilot with five reps. [02:21]`: the words, and the time at the end if any.
    private static func point(_ text: String) -> Point {
        // "… reps [02:21]." keeps its time: the stop after the bracket goes.
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        while let last = trimmed.last, ".,;".contains(last), trimmed.dropLast().hasSuffix("]") { trimmed.removeLast() }
        if trimmed.hasSuffix("]"), let open = trimmed.range(of: "[", options: .backwards),
           let time = MeetingNaming.parseClock(String(trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)])) {
            return Point(text: String(trimmed[..<open.lowerBound]).trimmingCharacters(in: .whitespaces), time: time)
        }
        return Point(text: trimmed, time: nil)
    }
}

/// Writing summaries, one meeting at a time each, and what is being written meanwhile, so
/// the transcript shows it as it comes, and leaving the page doesn't stop it.
@MainActor
@Observable
final class MeetingSummaries {
    static let shared = MeetingSummaries()

    /// What has come so far, by meeting id.
    private(set) var writing: [String: MeetingSummary] = [:]
    /// Why the last try didn't work, by meeting id.
    private(set) var failed: [String: String] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    func isWriting(_ meeting: Meeting) -> Bool { tasks[meeting.id] != nil }

    func summarize(_ meeting: Meeting, in library: MeetingLibrary) {
        guard tasks[meeting.id] == nil, !meeting.lines.isEmpty else { return }
        failed[meeting.id] = nil
        let choice = Settings.shared.styleEngine
        let engine = choice.shortName
        let id = meeting.id
        writing[id] = MeetingSummary(paragraph: "", groups: [], engine: engine)
        tasks[id] = Task { @MainActor in
            defer { tasks[id] = nil }
            do {
                let generator = try SummaryWriter(choice: choice, language: meeting.language)
                var last = MeetingSummary(paragraph: "", groups: [], engine: engine)
                for try await text in generator.write(lines: meeting.lines) {
                    guard !Task.isCancelled else { return }
                    last = MeetingSummary.fromModel(text, duration: meeting.duration)
                    last.engine = engine
                    writing[id] = last
                }
                guard !Task.isCancelled else { return }
                writing[id] = nil
                guard !last.isEmpty else {
                    failed[id] = "\(engine) sent nothing back. Try again in a minute."
                    return
                }
                library.setSummary(last, for: id)
            } catch {
                writing[id] = nil
                guard !Task.isCancelled else { return }
                failed[id] = Self.reason(error, engine: engine)
                Log.meetings.error("summary failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func stop(_ meeting: Meeting) {
        tasks[meeting.id]?.cancel()
        tasks[meeting.id] = nil
        writing[meeting.id] = nil
    }

    /// What went wrong and what to do, in words about a summary (the cloud client's own
    /// messages speak of "your text").
    private static func reason(_ error: Error, engine: String) -> String {
        if case CloudTextError.http(_, let code, _) = error, code == 429 || code >= 500 {
            return "\(engine) couldn\u{2019}t answer just now. Try again in a minute."
        }
        if case CloudTextError.declined = error {
            return "Claude wouldn\u{2019}t summarize this meeting."
        }
        if case CloudTextError.http(_, let code, _) = error, code != 401, code != 403 {
            return "\(engine) couldn\u{2019}t answer (\(code)). Try again in a minute."
        }
        return error.localizedDescription
    }
}

/// The model the Styles page picked, asked for a summary. A transcript longer than the model
/// can read at once is read in pieces, each noted in the same form, and the notes summarized.
struct SummaryWriter: Sendable {
    enum Backend: Sendable {
        case apple
        case cloud(CloudCredentials)
    }

    let backend: Backend
    /// Characters of transcript one call may carry.
    let window: Int

    init(choice: StyleEngineChoice, language: MeetingLanguage?) throws {
        switch choice {
        case .apple:
            // Apple's model turns Tamil down, and reads about four thousand tokens at once.
            if language == .tamil { throw SummaryError.appleNoTamil }
            backend = .apple
            window = 6_000
        case .claude:
            guard let key = Keychain.anthropicKey, !key.isEmpty else { throw CloudTextError.missingKey(.anthropic) }
            backend = .cloud(CloudCredentials(provider: .anthropic, apiKey: key))
            window = 300_000
        case .openRouter:
            guard let key = Keychain.openRouterKey, !key.isEmpty else { throw CloudTextError.missingKey(.openRouter) }
            backend = .cloud(CloudCredentials(provider: .openRouter, apiKey: key))
            window = 40_000
        case .local:
            guard let target = LocalModels.saved else { throw LocalModelError.noModel }
            backend = .cloud(.onThisMac(target))
            window = target.server.kind == .ollama ? 30_000 : 6_000
        }
    }

    static let system = """
        You summarize a meeting transcript for the person who recorded it. Write in English, \
        plainly, as notes a colleague would want.

        Answer in exactly this form and nothing else:
        SUMMARY: one or two sentences on what the meeting was about and where it ended up.
        DECIDED:
        - a decision [mm:ss]
        TO DO:
        - who does what [mm:ss]
        WORTH KNOWING:
        - a fact, a worry or a number worth keeping [mm:ss]

        Rules:
        - End every point with the time, in brackets, of the line it comes from, as written \
        in the transcript.
        - Call people exactly what the transcript calls them (a name, or Speaker 2). The \
        speaker labels can be wrong, so never guess who someone is.
        - Each point says only what the transcript says. When it is not clear who will do \
        something, leave the name out rather than guess.
        - Never put the same point in two groups. At most five points in a group. Leave a \
        group out when nothing belongs in it.
        - No greeting, no preamble, no closing line.
        """

    func write(lines: [MeetingLine]) -> AsyncThrowingStream<String, Error> {
        let transcript = lines.filter { !$0.isScreenshot }.map { line in
            "[\(MeetingNaming.clock(line.start))] \(line.speaker.map { "\($0): " } ?? "")\(line.text)"
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let pieces = Self.pieces(transcript, window: window)
                    let final: String
                    if pieces.count <= 1 {
                        final = "The transcript:\n\n" + (pieces.first ?? "")
                    } else {
                        // Each piece noted in the same form, then the notes summarized.
                        var notes: [String] = []
                        for (index, piece) in pieces.enumerated() {
                            try Task.checkCancellation()
                            notes.append(try await complete(
                                "Part \(index + 1) of \(pieces.count) of the transcript:\n\n" + piece))
                        }
                        final = "These are notes on each part of one meeting, in order. Summarize the whole meeting from them.\n\n"
                            + notes.joined(separator: "\n\n")
                    }
                    for try await text in stream(final) { continuation.yield(text) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Whole lines, as many as fit in each piece.
    private static func pieces(_ lines: [String], window: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for line in lines {
            if !current.isEmpty, current.count + line.count + 1 > window {
                out.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : "\n") + String(line.prefix(window))
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private func complete(_ user: String) async throws -> String {
        switch backend {
        case .apple:
            try Self.checkApple()
            let session = LanguageModelSession(instructions: Self.system)
            return try await session.respond(to: user, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 600)).content
        case .cloud(let credentials):
            return try await CloudTextClient.complete(
                system: Self.system, user: user, maxTokens: 1_200, temperature: 0.2,
                credentials: credentials, timeout: credentials.provider == .local ? CloudTextClient.localTimeout : 120)
        }
    }

    /// The answer so far, the whole of it each time.
    private func stream(_ user: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch backend {
                    case .apple:
                        try Self.checkApple()
                        let session = LanguageModelSession(instructions: Self.system)
                        let stream = session.streamResponse(to: user, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 800))
                        for try await snapshot in stream { continuation.yield(snapshot.content) }
                    case .cloud(let credentials):
                        var text = ""
                        let pieces = CloudTextClient.stream(
                            system: Self.system, user: user, jpeg: nil, maxTokens: 1_500, temperature: 0.2,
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

    private static func checkApple() throws {
        guard SystemLanguageModel.default.availability == .available else {
            throw StyleError.appleModelUnavailable(FoundationModelFormatter.unavailableReason ?? "The on-device model is unavailable.")
        }
    }
}

enum SummaryError: LocalizedError {
    case appleNoTamil

    var errorDescription: String? {
        switch self {
        case .appleNoTamil:
            "Apple\u{2019}s model can\u{2019}t read Tamil. Pick Claude or your own model on the Styles page to summarize this meeting."
        }
    }
}

// MARK: - Checking it from the command line

/// `SigmaFlow --summary-check TRANSCRIPT.md [--engine apple|claude|openRouter|local]` summarizes
/// that transcript as Summarize would, prints the summary as it would be written into the .md,
/// and quits; the file itself is left alone. A cloud engine reads its key from the Keychain.
enum SummaryCheck {
    @MainActor
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--summary-check"), index + 1 < args.count else { return false }
        let file = URL(fileURLWithPath: args[index + 1])
        let choice = args.firstIndex(of: "--engine").flatMap { $0 + 1 < args.count ? StyleEngineChoice(rawValue: args[$0 + 1]) : nil }
            ?? Settings.shared.styleEngine
        Task { @MainActor in
            do {
                let text = try String(contentsOf: file, encoding: .utf8)
                let parsed = MeetingMarkdown.parse(text)
                let started = Date()
                var last = ""
                for try await sofar in try SummaryWriter(choice: choice, language: parsed.language).write(lines: parsed.lines) {
                    last = sofar
                }
                var summary = MeetingSummary.fromModel(last, duration: parsed.duration ?? .infinity)
                summary.engine = choice.shortName
                print(summary.markdown)
                print("[\(choice.shortName), \(parsed.lines.count) lines, \(String(format: "%.1f", Date().timeIntervalSince(started))) s]")
                exit(0)
            } catch {
                print("error: \(error.localizedDescription)")
                exit(1)
            }
        }
        return true
    }
}
