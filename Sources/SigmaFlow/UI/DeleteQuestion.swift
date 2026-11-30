import SigmaFlowDictionary
import AppKit
import SwiftUI

/// What a delete is about to take, waiting for the user's answer.
struct DeleteQuestion: Identifiable {
    enum Subject {
        case meetings([Meeting])
        /// One photo or screenshot, as the transcript names it ("Photos/…jpg").
        case picture(Meeting, path: String, time: Double, isScreenshot: Bool)
        /// Dictations from the Transcriptions page.
        case transcriptions([DictationRun])
        /// Every learned rule, from the Dictionary's Delete all learned.
        case learned([DictionaryEntry])
    }

    let id = UUID()
    let subject: Subject
}

/// The small window every delete stops at (docs/mockups/delete-recordings.html round 2, 4).
/// It opens in the middle of the page, never under the pointer, so a second click lands on
/// nothing; Delete stays dim for a moment, so the double-click that opened it can't also
/// answer it. Cancel is the white button, and both Return and Esc press it: Delete needs a
/// click of its own. A click outside cancels too.
///
/// Since 30 Nov 2026 (Explorations, "Delete question", option 3) it also says what leaves
/// the Mac, because people did not know that deleting here deletes the files there (Gokul):
/// what goes on the left, and on the right what happens to it, every kind of file with its
/// size, and where it is. Files go to the Trash and the question says so; dictations and
/// learned words are lines inside a file, so it says they don't, and that Undo is the way
/// back.
struct DeleteQuestionView: View {
    let question: DeleteQuestion
    /// "meeting", "conversation".
    let noun: String
    let onCancel: () -> Void
    let onDelete: () -> Void

    @State private var isArmed = false
    private let facts: DeleteFacts

    init(question: DeleteQuestion, noun: String, onCancel: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.question = question
        self.noun = noun
        self.onCancel = onCancel
        self.onDelete = onDelete
        facts = DeleteFacts(question.subject, noun: noun)
    }

    var body: some View {
        ZStack {
            DS.Color.questionVeil
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)
            HStack(alignment: .top, spacing: 0) {
                preview
                    .padding(DS.Material.questionPad)
                    .frame(width: DS.Material.questionPreviewWidth, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(DS.Color.bg200)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(DS.Color.border).frame(width: DS.Border.hairline)
                    }
                words
                    .padding(DS.Material.questionPad)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: DS.Material.questionWidth)
            .background(DS.Color.questionFill)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card).strokeBorder(DS.Color.borderStrong, lineWidth: DS.Border.hairline))
            .shadow(color: DS.Shadow.window.color, radius: DS.Shadow.window.radius, x: DS.Shadow.window.x, y: DS.Shadow.window.y)
            // Return and Esc: both are Cancel.
            Group {
                Button("", action: onCancel).keyboardShortcut(.defaultAction)
                Button("", action: onCancel).keyboardShortcut(.cancelAction)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .task {
            try? await Task.sleep(for: .seconds(DS.Motion.deleteArm))
            isArmed = true
        }
    }

    // MARK: Left: what goes

    private var preview: some View {
        VStack(alignment: .leading, spacing: DS.Space.base) {
            picture
                .frame(width: DS.Material.questionThumbWidth, height: pictureHeight)
            Text(facts.previewTitle)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !facts.previewMeta.isEmpty {
                Text(facts.previewMeta)
                    .font(DS.Font.monoSmall)
                    .foregroundStyle(DS.Color.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch facts.preview {
        case .tile(let icon):
            Tile { CarbonIcon(name: icon, size: DS.Control.iconSize).foregroundStyle(DS.Color.dim) }
        case .photos(let urls, let more):
            HStack(spacing: DS.Space.tight) {
                Photo(url: urls.first)
                if urls.count > 1 || more > 0 {
                    VStack(spacing: DS.Space.tight) {
                        if urls.count > 1 { Photo(url: urls[1]) }
                        if more > 0 {
                            Tile {
                                Text("+\(more.formatted())").font(DS.Font.monoSmall).foregroundStyle(DS.Color.inkSecondary)
                            }
                        }
                    }
                    .frame(width: DS.Material.questionSideThumb)
                }
            }
        case .stack(let icon):
            ZStack(alignment: .topLeading) {
                Tile { EmptyView() }
                    .padding(.leading, DS.Space.roomy).padding(.bottom, DS.Space.roomy)
                Tile { EmptyView() }
                    .padding(DS.Space.snug)
                Tile { CarbonIcon(name: icon, size: DS.Control.iconSize).foregroundStyle(DS.Color.dim) }
                    .padding(.top, DS.Space.roomy).padding(.trailing, DS.Space.roomy)
            }
        case .picture(let url):
            Photo(url: url)
        case .quote(let text):
            Tile(alignment: .topLeading) {
                Text(text)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.inkSecondary)
                    .lineLimit(DS.Material.questionQuoteLines)
                    .padding(.horizontal, DS.Space.base)
                    .padding(.vertical, DS.Space.snug)
            }
        case .words(let fixes, let more):
            // Each fix as heard and as written, “ad manager” → “ADManager” (Gokul, 30 Nov
            // 2026). More than fit run on past the box's foot and fade out there, so the box
            // reads as the top of a longer list; no "and 62 more" line pretending to be a fix.
            Tile(alignment: .topLeading) {
                // Each line keeps its full height (a long pair wraps, never "AD…") and the
                // list runs past the box, which clips it.
                VStack(alignment: .leading, spacing: DS.Space.snug) {
                    ForEach(Array(fixes.enumerated()), id: \.offset) { _, fix in
                        fixLine(fix).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .font(DS.Font.caption)
                .padding(.horizontal, DS.Space.base)
                .padding(.vertical, DS.Space.snug)
                // The box's exact size: a flexible frame would grow to the whole list and
                // carry the fade below the box, out of sight.
                .frame(width: DS.Material.questionThumbWidth, height: DS.Material.questionWordsHeight, alignment: .topLeading)
                .clipped()
                .mask {
                    // Only the mask's opacity counts; it fades the words, it paints nothing.
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(more > 0 ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: DS.Material.questionFade)
                    }
                }
            }
        }
    }

    /// The box is taller for a list of fixes than for a picture: four or so show before
    /// the fade.
    private var pictureHeight: CGFloat {
        if case .words = facts.preview { return DS.Material.questionWordsHeight }
        return DS.Material.questionThumbHeight
    }

    /// “heard” → “written”, the written word brighter; a plain term is just “written”.
    private func fixLine(_ fix: DeleteFacts.Fix) -> Text {
        let written = Text("\u{201C}\(fix.write)\u{201D}").foregroundStyle(DS.Color.ink)
        guard !fix.hear.isEmpty else { return written }
        return Text("\u{201C}\(fix.hear)\u{201D}").foregroundStyle(DS.Color.inkSecondary)
            + Text(" \u{2192} ").foregroundStyle(DS.Color.dim)
            + written
    }

    // MARK: Right: what happens

    private var words: some View {
        VStack(alignment: .leading, spacing: DS.Space.roomy) {
            Text(facts.title)
                .font(DS.Font.rowTitleLarge)
                .foregroundStyle(DS.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(facts.explanation)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !facts.chips.isEmpty || facts.place != nil {
                VStack(alignment: .leading, spacing: DS.Space.snug) {
                    WrapLayout(spacing: DS.Space.snug, lineSpacing: DS.Space.snug) {
                        ForEach(facts.chips, id: \.text) { FileChip(icon: $0.icon, text: $0.text) }
                    }
                    if let place = facts.place {
                        Text(place)
                            .font(DS.Font.monoSmall)
                            .foregroundStyle(DS.Color.dim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            HStack(spacing: DS.Space.snug) {
                Text(facts.total)
                    .font(DS.Font.mono)
                    .foregroundStyle(DS.Color.ink)
                    .lineLimit(1)
                Spacer(minLength: DS.Space.snug)
                AppButton(title: "Cancel", kind: .inverted, action: onCancel)
                AppButton(title: facts.deleteTitle, kind: .secondary, isEnabled: isArmed, action: onDelete)
            }
            .padding(.top, DS.Space.snug)
        }
    }
}

// MARK: - Pieces

/// The rounded box every picture on the left sits in.
private struct Tile<Content: View>: View {
    var alignment: Alignment = .center
    @ViewBuilder var content: Content

    var body: some View {
        RoundedRectangle(cornerRadius: DS.Radius.chip)
            .fill(DS.Color.gray200)
            .overlay(alignment: alignment) { content }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.chip))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.chip).strokeBorder(DS.Color.border, lineWidth: DS.Border.hairline))
    }
}

/// A photo or screenshot, filling its box.
private struct Photo: View {
    let url: URL?

    var body: some View {
        Tile {
            if let url, let image = ThumbCache.image(url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                CarbonIcon(name: "image", size: DS.Control.iconSize).foregroundStyle(DS.Color.dim)
            }
        }
    }
}

/// One kind of file and its size: "Video 742 MB".
private struct FileChip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: DS.Control.iconGapCompact) {
            CarbonIcon(name: icon, size: DS.Control.iconSizeTiny)
            Text(text).font(DS.Font.mono).lineLimit(1)
        }
        .foregroundStyle(DS.Color.inkSecondary)
        .padding(.horizontal, DS.Space.snug)
        .frame(height: DS.Control.heightCompact)
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.chip).strokeBorder(DS.Color.border, lineWidth: DS.Border.hairline))
    }
}

// MARK: - What the question says

/// Everything the question says about one delete, worked out once from the files on disk
/// when it opens: a meeting folder holds a few dozen files at most.
@MainActor
struct DeleteFacts {
    enum Preview {
        /// A recording with no pictures: its kind as an icon.
        case tile(icon: String)
        /// A recording's pictures: up to two, and how many more.
        case photos([URL], more: Int)
        /// Several recordings.
        case stack(icon: String)
        case picture(URL)
        case quote(String)
        /// Learned fixes: the first few, and how many more run on past the box.
        case words([Fix], more: Int)
    }

    struct Chip {
        let icon: String
        let text: String
    }

    /// One learned rule: what the engine heard (empty for a plain term) and what is typed.
    struct Fix {
        let hear: String
        let write: String
    }

    var preview: Preview
    var previewTitle: String
    var previewMeta = ""
    var title: String
    var explanation: String
    var chips: [Chip] = []
    /// Where the files are, as a path.
    var place: String?
    var total: String
    var deleteTitle = "Delete"

    init(_ subject: DeleteQuestion.Subject, noun: String) {
        switch subject {
        case .meetings(let meetings):
            self = Self.meetings(meetings, noun: noun)
        case .picture(let meeting, let path, let time, let isScreenshot):
            self = Self.picture(meeting, path: path, time: time, isScreenshot: isScreenshot, noun: noun)
        case .transcriptions(let runs):
            self = Self.dictations(runs)
        case .learned(let entries):
            self = Self.learned(entries)
        }
    }

    private init(preview: Preview, previewTitle: String, title: String, explanation: String, total: String) {
        self.preview = preview
        self.previewTitle = previewTitle
        self.title = title
        self.explanation = explanation
        self.total = total
    }

    // MARK: Meetings and conversations

    private static func meetings(_ meetings: [Meeting], noun: String) -> DeleteFacts {
        let one = meetings.count == 1
        var recordings = Tally(), transcripts = Tally(), videos = Tally(), photos = Tally(), screens = Tally()
        var everything: Int64 = 0
        var pictures: [URL] = []
        for meeting in meetings {
            if let url = meeting.audioURL { recordings.add(url) }
            if let url = meeting.transcriptURL { transcripts.add(url) }
            if let url = meeting.videoURL { videos.add(url) }
            let inPhotos = files(in: meeting.folder.appendingPathComponent("Photos"))
            let inScreens = files(in: meeting.folder.appendingPathComponent("Screens"))
            inPhotos.forEach { photos.add($0) }
            inScreens.forEach { screens.add($0) }
            pictures += inPhotos + inScreens
            everything += folderSize(meeting.folder)
        }

        let first = meetings.first
        let preview: Preview
        if !one {
            preview = .stack(icon: meetings.contains { $0.videoURL != nil } ? "video" : "microphone")
        } else if !pictures.isEmpty {
            let shown = Array(pictures.prefix(2))
            preview = .photos(shown, more: pictures.count - shown.count)
        } else {
            preview = .tile(icon: first?.videoURL != nil ? "video" : "microphone")
        }

        var facts = DeleteFacts(
            preview: preview,
            previewTitle: one ? (first.map(displayName) ?? "") : "\(meetings.count.formatted()) \(noun)s",
            title: one ? "Delete this \(noun)?" : "Delete \(meetings.count.formatted()) \(noun)s?",
            explanation: one
                ? "This deletes it from SigmaFlow and its folder from your Mac. It waits in the Trash until you empty it."
                : "This deletes them from SigmaFlow and their folders from your Mac. They wait in the Trash until you empty it.",
            total: "\(bytes(everything)) in all")
        if one, let first {
            var meta = longDate(first.date)
            var second = ["\(MeetingNaming.minutes(first.duration)) min"]
            if first.speakerCount > 0 {
                second.append("\(first.speakerCount) speaker\(first.speakerCount == 1 ? "" : "s")")
            }
            meta += "\n" + second.joined(separator: ", ")
            facts.previewMeta = meta
        } else {
            facts.previewMeta = meetings.prefix(DS.Material.questionNames).map(displayName).joined(separator: "\n")
            if meetings.count > DS.Material.questionNames {
                facts.previewMeta += "\nand \((meetings.count - DS.Material.questionNames).formatted()) more"
            }
            facts.deleteTitle = "Delete \(meetings.count.formatted())"
        }
        facts.chips = [
            recordings.chip(icon: "microphone", one: "Recording", many: "recordings", single: one),
            transcripts.chip(icon: "document", one: "Transcript", many: "transcripts", single: one),
            videos.chip(icon: "video", one: "Video", many: "videos", single: one),
            photos.chip(icon: "image", one: "photo", many: "photos", single: false),
            screens.chip(icon: "image", one: "screenshot", many: "screenshots", single: false),
        ].compactMap { $0 }
        // The folder they sit in: the month's, or the common one above several.
        let parents = Set(meetings.map { $0.folder.deletingLastPathComponent() })
        facts.place = (parents.count == 1 ? parents.first : commonFolder(Array(parents))).map(tilde)
        return facts
    }

    /// A recording's title when it has one, else its date name.
    private static func displayName(_ meeting: Meeting) -> String { meeting.title ?? meeting.name }

    // MARK: One picture

    private static func picture(_ meeting: Meeting, path: String, time: Double, isScreenshot: Bool, noun: String) -> DeleteFacts {
        let url = meeting.folder.appendingPathComponent(path)
        let kind = isScreenshot ? "screenshot" : "photo"
        var facts = DeleteFacts(
            preview: .picture(url),
            previewTitle: "[\(MeetingNaming.clock(time))]",
            title: "Delete this \(kind)?",
            explanation: "This takes the \(kind) out of the \(noun) and deletes its file from your Mac. It waits in the Trash until you empty it.",
            total: "The rest stays")
        facts.previewMeta = displayName(meeting)
        facts.chips = [Chip(icon: "image", text: "\(kind.capitalized) \(bytes(fileSize(url)))")]
        facts.place = path
        return facts
    }

    // MARK: Dictations

    private static func dictations(_ runs: [DictationRun]) -> DeleteFacts {
        let one = runs.count == 1
        let ordered = runs.sorted { $0.date < $1.date }
        let wordCount = runs.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        var facts = DeleteFacts(
            preview: .quote(runs.first?.text ?? ""),
            previewTitle: one ? "1 dictation" : "\(runs.count.formatted()) dictations",
            title: one ? "Delete this dictation?" : "Delete \(runs.count.formatted()) dictations?",
            explanation: (one
                ? "Each dictation is a line in a monthly file on your Mac. Deleting takes this one out of its file, not into the Trash."
                : "Each dictation is a line in a monthly file on your Mac. Deleting takes these out of those files, not into the Trash.")
                + " Undo works for a few seconds after.",
            total: "\(wordCount.formatted()) word\(wordCount == 1 ? "" : "s") in all")
        if let first = ordered.first, let last = ordered.last {
            let a = shortDate(first.date), b = shortDate(last.date)
            facts.previewMeta = a == b ? a : "\(a) to \(b)"
        }
        if !one { facts.deleteTitle = "Delete \(runs.count.formatted())" }
        // One chip per month file, newest first, as the files are listed in Finder.
        var lines: [String: Int] = [:]
        for run in runs { lines[DictationMarkdown.relativePath(for: run.date), default: 0] += 1 }
        facts.chips = lines.keys.sorted(by: >).map { path in
            let count = lines[path] ?? 0
            return Chip(icon: "document", text: "\((path as NSString).lastPathComponent), \(count) line\(count == 1 ? "" : "s")")
        }
        let years = Set(lines.keys.map { ($0 as NSString).deletingLastPathComponent })
        if let folder = RunLog.dictationsFolder {
            facts.place = tilde(years.count == 1 ? folder.appendingPathComponent(years.first ?? "") : folder)
        }
        return facts
    }

    // MARK: Learned words

    private static func learned(_ entries: [DictionaryEntry]) -> DeleteFacts {
        let all = DictionaryStore.shared.entries.count
        let own = max(0, all - entries.count)
        // More than the box holds, so the last ones run into its fade.
        let shown = entries.prefix(DS.Material.questionFixes).map {
            Fix(hear: $0.kind == .correction ? $0.hear : "", write: $0.write)
        }
        var explanation = "SigmaFlow learned these from words you fixed. Deleting takes them out of your dictionary, not into the Trash."
        if own > 0 { explanation += " The \(own.formatted()) you added yourself stay." }
        explanation += " Undo works for a few seconds after."
        var facts = DeleteFacts(
            preview: .words(shown, more: entries.count - shown.count),
            previewTitle: "\(entries.count.formatted()) learned word\(entries.count == 1 ? "" : "s")",
            title: entries.count == 1 ? "Delete this learned word?" : "Delete all \(entries.count.formatted()) learned words?",
            explanation: explanation,
            total: "\(entries.count.formatted()) of \(all.formatted()) words")
        let dates = entries.compactMap(\.learnedOn).sorted()
        if let first = dates.first, let last = dates.last {
            let a = shortDate(first), b = shortDate(last)
            facts.previewMeta = "Learned " + (a == b ? a : "\(a) to \(b)")
        }
        if entries.count > 1 { facts.deleteTitle = "Delete \(entries.count.formatted())" }
        let file = DictionaryStore.fileURL
        facts.chips = [Chip(icon: "document", text: "\(file.lastPathComponent), \(entries.count.formatted()) line\(entries.count == 1 ? "" : "s")")]
        facts.place = tilde(file.deletingLastPathComponent())
        return facts
    }

    // MARK: Files and words

    /// How many files of one kind, and how big together.
    @MainActor
    private struct Tally {
        var count = 0
        var size: Int64 = 0

        mutating func add(_ url: URL) {
            count += 1
            size += fileSize(url)
        }

        /// "Recording 11.5 MB" for one meeting's one file, "3 recordings 31.6 MB" otherwise.
        func chip(icon: String, one: String, many: String, single: Bool) -> Chip? {
            guard count > 0 else { return nil }
            let label = single && count == 1 ? one : "\(count.formatted()) \(count == 1 ? one.lowercased() : many)"
            return Chip(icon: icon, text: "\(label) \(bytes(size))")
        }
    }

    private static func files(in folder: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        return found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Everything in the folder, so the total is what really leaves, whatever else is in it.
    private static func folderSize(_ folder: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk { total += fileSize(url) }
        return total
    }

    private static func commonFolder(_ folders: [URL]) -> URL? {
        guard var common = folders.first?.standardizedFileURL.pathComponents else { return nil }
        for folder in folders.dropFirst() {
            let parts = folder.standardizedFileURL.pathComponents
            common = Array(zip(common, parts).prefix { $0 == $1 }.map(\.0))
        }
        return common.isEmpty ? nil : URL(fileURLWithPath: NSString.path(withComponents: common))
    }

    private static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private static let sizes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static func bytes(_ count: Int64) -> String { sizes.string(fromByteCount: count) }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter
    }

    private static let long = formatter("EEE d MMM, h.mm a")
    private static let short = formatter("d MMM")

    /// "Tue 10 Nov, 12.36 pm".
    private static func longDate(_ date: Date) -> String { long.string(from: date) }
    /// "29 Oct".
    private static func shortDate(_ date: Date) -> String { short.string(from: date) }
}
