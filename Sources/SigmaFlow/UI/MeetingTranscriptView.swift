import AppKit
import SwiftUI

/// One meeting's transcript, to docs/mockups/meetings-simple.html tab 02.
///
/// The name, Play and the column bar stay put; only the transcript scrolls, inside its card,
/// and a short meeting ends where its text ends. Copy (.md) and Download (.md) sit on the
/// transcript itself, the same width as each other. Nothing is downloaded: the .md is
/// already in its meeting folder, so Download shows it there in Finder.
///
/// Opened from a search, the searched word is underlined, the lines without it fall back,
/// and the transcript starts at the first match (Gokul, 5D).
///
/// Transcribe again sits on the bar beside the pair, as a ghost so it does not compete with
/// them, and redoes the meeting as English or as Tamil and English, replacing the .md
/// (docs/mockups/meeting-language.html, 1B 2B 3A 4B).
///
/// A meeting recorded with video has it in a column left of the lines, and Play plays the
/// video (docs/mockups/meeting-video.html, 22). The bar then names that column, Video, in
/// place of Time and Transcription, which leaves Copy and Download room.
///
/// Deleting (docs/mockups/delete-recordings.html round 2): the whole meeting from faint text
/// in the card's fixed foot (3 Dec 2026; it was after the last line), a photo or a
/// screenshot from a faint bin on its larger view. Nothing near the title or Play.
struct MeetingTranscriptView: View {
    let meeting: Meeting
    /// Meetings', or Conversations': where renames and Transcribe again happen.
    var library: MeetingLibrary = .shared
    /// The page the back button returns to.
    var backTitle = "Meetings"
    let query: String
    /// The row a search moment opened it at: scrolled to, and lightly filled while it is open
    /// (docs/mockups/picture-search.html, 03).
    var focusRow: Int? = nil
    let onBack: () -> Void
    let onRename: (String) -> Void
    /// Both ask first: the page opens the question.
    var onDelete: () -> Void = {}
    var onDeletePicture: (_ path: String, _ time: Double, _ isScreenshot: Bool) -> Void = { _, _, _ in }
    /// Something covers the transcript (a question, a picture opened large): a click there
    /// must not also play the line under it.
    var isCovered = false

    @State private var isEditing = false
    @State private var isHoveringTitle = false
    /// The title being typed, made when the header opens for it and let go when it closes.
    @State private var titleEdit: InPlaceEdit?
    @State private var didCopy = false
    @State private var listHeight: CGFloat = 0
    @State private var player = MeetingPlayer.shared
    @State private var claude = ClaudeConnection.shared
    /// Ask Claude's questions are open under it (docs/mockups/ask-claude.html, 4C).
    @State private var isAsking = false
    /// The line open to be changed (a double click), and what is typed in it.
    @State private var editingRow: Int?
    @State private var draft = ""
    /// A word just fixed whose other places are offered, on the row it was fixed in, with
    /// the lines as they were then (the places point into them).
    @State private var fix: (row: Int, fix: WordFix, lines: [MeetingLine])?
    /// Transcribe again asked for: it replaces every change, so it asks first (2C).
    @State private var redoLanguage: MeetingLanguage?
    /// Your changes (5 Dec 2026, Paper Explorations 5.1 to 5.4): the changed line whose As
    /// heard card is open, whether the pointer is on its pencil or on the card (it closes a
    /// moment after leaving both), and the line just changed, with Undo beside its pencil.
    @State private var heardRow: Int?
    @State private var heardPointer: Set<HeardPointer> = []
    @State private var justChanged: (row: Int, before: MeetingLine)?
    @State private var summaries = MeetingSummaries.shared
    @State private var tab: SummaryTabs.Tab = .transcript
    @Environment(\.isSnapshotting) private var isSnapshotting

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// While a Transcribe again runs.
    private var redoProgress: Double? { library.progress[meeting.id] }

    /// A picture just deleted here, while Undo is offered: the rows as they were, so it
    /// keeps its place.
    private var removedPicture: MeetingLibrary.RemovedPicture? {
        library.lastPicture.flatMap { $0.meetingID == meeting.id ? $0 : nil }
    }

    private var shownLines: [MeetingLine] { removedPicture?.lines ?? meeting.lines }

    /// This meeting is playing or paused part way: its video when it has one, else its audio.
    private var isLoaded: Bool { meeting.playbackURL != nil && player.playing == meeting.playbackURL }

    /// The line the sound is in: the last one starting at or before it, playing or paused
    /// (docs/mockups/conversation-playback.html, 3A).
    private var playingRow: Int? {
        guard isLoaded else { return nil }
        return shownLines.lastIndex { $0.start <= player.elapsed } ?? (shownLines.isEmpty ? nil : 0)
    }

    private func isHit(_ line: MeetingLine) -> Bool {
        !trimmedQuery.isEmpty && line.text.localizedCaseInsensitiveContains(trimmedQuery)
    }

    /// Lines without the searched words fall back only when some line has them, and not when
    /// a moment opened the transcript: a search that found it by meaning fades nothing.
    private var fadesMisses: Bool { focusRow == nil && meeting.lines.contains(where: isHit) }

    // MARK: The summary (4B; beside a video, 4A)

    private var isSummarizing: Bool { summaries.isWriting(meeting) }
    private var summaryFailure: String? { summaries.failed[meeting.id] }
    /// What has come while it writes, else the one in the .md.
    private var shownSummary: MeetingSummary? { summaries.writing[meeting.id] ?? meeting.summary }
    /// The tabs show once there is a summary, or one is being written or just failed.
    private var hasSummary: Bool { shownSummary != nil || isSummarizing || summaryFailure != nil }
    private var showsSummary: Bool { hasSummary && tab == .summary }

    private func summarize() {
        tab = .summary
        summaries.summarize(meeting, in: library)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppButton(title: backTitle, icon: "arrow--left", action: onBack)
                .padding(.leading, -DS.Control.padXQuiet)
                .padding(.bottom, DS.Space.base)
            header
                .padding(.bottom, DS.Space.wide)
            Card {
                // Over the lines: a mark's line shows under the track (5.4).
                bar.zIndex(1)
                if let video = meeting.videoURL {
                    HStack(alignment: .top, spacing: 0) {
                        MeetingVideoColumn(meeting: meeting, video: video)
                        Rectangle().fill(DS.Color.border).frame(width: DS.Border.hairline)
                        VStack(spacing: 0) {
                            if showsSummary { summaryBody(isNarrow: true) } else { transcript }
                        }
                    }
                } else if showsSummary {
                    summaryBody(isNarrow: false)
                } else {
                    transcript
                }
                // The card's fixed foot, never scrolled with the lines (Gokul, 3 Dec 2026: it
                // showed only once the last line was reached), across the video column too.
                if !showsSummary, redoProgress == nil { footer }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, DS.Space.pageTop)
        .padding(.horizontal, DS.Space.pageSide)
        .padding(.bottom, DS.Space.pageBottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Ask Claude's questions, over everything, right edge under the button's; a click
        // anywhere else or Esc closes them.
        .overlayPreferenceValue(AskClaudeAnchor.self) { anchor in
            if isAsking, let anchor {
                GeometryReader { proxy in
                    let button = proxy[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { isAsking = false }
                        AskClaudeQuestions(meeting: meeting, noun: library.noun) { text in
                            isAsking = false
                            claude.ask(text)
                        }
                        .offset(x: button.maxX - DS.Material.askQuestionsWidth, y: button.maxY + DS.Space.tight)
                    }
                }
            }
        }
        // A changed line's As heard card, under its pencil, right edges together (5.2).
        .overlayPreferenceValue(HeardAnchor.self) { anchor in
            if let heardRow, let anchor, meeting.lines.indices.contains(heardRow), let heard = meeting.lines[heardRow].heard {
                GeometryReader { proxy in
                    let pencil = proxy[anchor]
                    HeardCard(line: meeting.lines[heardRow], heard: heard) { putBack(heardRow) }
                        .onHover { pointHeard(.card, $0) }
                        .offset(x: pencil.maxX - DS.Material.heardCardWidth, y: pencil.maxY + DS.Space.snug)
                }
            }
        }
        .onExitCommand { isAsking = false }
        .overlay {
            if let redoLanguage {
                AskFirstQuestion(
                    title: "Transcribe again as \(redoLanguage.label)?",
                    detail: "SigmaFlow hears the recording again, and any changes you made to this transcript are replaced.",
                    confirm: "Transcribe again",
                    onCancel: { self.redoLanguage = nil },
                    onConfirm: {
                        self.redoLanguage = nil
                        editingRow = nil
                        library.transcribe(meeting, language: redoLanguage)
                    })
            }
        }
        // Leaving the transcript (back, another page, the window closed) stops the audio.
        .onDisappear {
            player.stop()
            isAsking = false
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.wide) {
            VStack(alignment: .leading, spacing: DS.Space.headerGap) {
                if isEditing, let titleEdit {
                    // In place, like the list (10 Dec 2026): the date stays where it was
                    // drawn, the title becomes editable where it stands in the box every
                    // edit in place draws, and Cancel and Save sit to its right (11D).
                    HStack(spacing: 0) {
                        if let base = titleBase {
                            Text(base + NameColumns.dash.trimmingCharacters(in: .whitespaces))
                                .font(DS.Font.title)
                                .foregroundStyle(DS.Color.ink)
                                .fixedSize()
                                .padding(.trailing, Self.titleSpace)
                            InPlaceTitleField(edit: titleEdit, font: DS.Font.title)
                        } else {
                            RenameField(meeting: meeting, font: DS.Font.title, edit: titleEdit)
                        }
                        Spacer(minLength: DS.Space.wide)
                        EditActions(onCancel: titleEdit.cancel, onSave: titleEdit.save)
                    }
                } else {
                    HStack(spacing: DS.Space.snug) {
                        // Wraps rather than ends in "…": a renamed meeting's title runs long
                        // beside Ask Claude and Play.
                        Text(meeting.name)
                            .font(DS.Font.title)
                            .foregroundStyle(DS.Color.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        AppButton(title: "", icon: "edit") { isEditing = true }
                            .opacity(isHoveringTitle ? 1 : 0)
                    }
                    .onHover { isHoveringTitle = $0 }
                }
                if !facts.isEmpty {
                    HStack(spacing: DS.Space.wide) {
                        ForEach(facts, id: \.label) { fact in
                            HStack(spacing: DS.Space.snug) {
                                Text(fact.label).foregroundStyle(DS.Color.dim)
                                Text(fact.value).foregroundStyle(DS.Color.inkSecondary)
                            }
                            .font(DS.Font.caption)
                        }
                    }
                }
                // The speakers, each one renamable where it stands (Gokul, 14 Oct 2026, 1B).
                if !meeting.speakerLabels.isEmpty, redoProgress == nil {
                    SpeakerRow(labels: meeting.speakerLabels) { old, new in
                        library.renameSpeaker(meeting, from: old, to: new)
                    }
                }
            }
            // First call on the width, so the rename field is offered everything Play leaves.
            .layoutPriority(1)
            Spacer(minLength: 0)
            // Play left the header on 3 Dec 2026 (Gokul: away from what it plays). It is the
            // transcript bar now, or on the video itself. Summarize sits beside Ask Claude until
            // the meeting has a summary; it never runs by itself.
            HStack(alignment: .top, spacing: DS.Space.snug) {
                if !hasSummary, !meeting.lines.isEmpty, redoProgress == nil {
                    AppButton(title: "Summarize", kind: .secondary, icon: "ai-generate", action: summarize)
                        .fixedSize()
                }
                askClaude
            }
        }
        .onChange(of: isEditing, initial: true) { _, editing in
            titleEdit = editing ? InPlaceEdit(meeting.title ?? "", onSave: { title in
                isEditing = false
                onRename(library.rename(meeting, title: title))
            }, onCancel: { isEditing = false }) : nil
        }
    }

    /// About this one recording (docs/mockups/ask-claude.html, 3C): before Claude has
    /// SigmaFlow its first click brings Claude's Install box, after that the questions.
    /// Nothing when Claude Desktop isn't on this Mac.
    @ViewBuilder
    private var askClaude: some View {
        if claude.status != .claudeNotInstalled {
            // Claude's own mark, not Anthropic's (Gokul, 3 Dec 2026).
            AppButton(title: "Ask Claude", kind: .secondary, icon: "claude") {
                if claude.status == .connected { isAsking.toggle() } else { claude.connect() }
            }
            .fixedSize()
            .anchorPreference(key: AskClaudeAnchor.self, value: .bounds) { $0 }
        }
    }

    /// The date, time and length the name starts with, " -" and all, when the name is in
    /// the app's shape; nil for a name renamed into something else in Finder.
    private var titleBase: String? {
        let base = MeetingNaming.name(for: meeting.date, duration: meeting.duration)
        return meeting.name.hasPrefix(base) ? base + " " : nil
    }

    /// One space in the title's face: a space at the end of a Text is easy to lose.
    private static let titleSpace: CGFloat = {
        let face = NSFont(name: DS.Font.pixel, size: DS.Font.titleSize) ?? .systemFont(ofSize: DS.Font.titleSize)
        return ceil((" " as NSString).size(withAttributes: [.font: face]).width)
    }()

    /// No Speakers count (10 Dec 2026, Gokul): "Speakers 2" right above the chips Speaker 1
    /// and Speaker 2 read as one more speaker, and the chips already say how many.
    private var facts: [(label: String, value: String)] {
        var out: [(String, String)] = []
        if let app = meeting.app { out.append(("From", app)) }
        if let language = meeting.language { out.append(("Language", language.label)) }
        if !trimmedQuery.isEmpty, meeting.lines.contains(where: isHit) { out.append(("Found", "“\(trimmedQuery)”")) }
        return out.map { (label: $0.0, value: $0.1) }
    }

    // MARK: The bar on the transcript

    private var bar: some View {
        HStack(spacing: 0) {
            if meeting.videoURL != nil {
                // Over the video column; the tabs start where the lines do.
                Eyebrow("Video", color: DS.Color.dim)
                    .frame(width: hasSummary ? DS.Material.videoColumn - DS.Space.rowPadX + DS.Border.hairline : nil, alignment: .leading)
                if hasSummary { SummaryTabs(selection: $tab).padding(.leading, DS.Space.rowPadX) }
                Spacer(minLength: DS.Space.roomy)
            } else {
                if hasSummary { SummaryTabs(selection: $tab).padding(.trailing, DS.Space.wide) }
                // The player, where Time and Transcription were (pick A, 3 Dec 2026). It stays
                // on the Summary tab: a point's time plays here.
                PlayerControls(url: meeting.playbackURL, duration: meeting.duration, changes: changeMarks)
                    .padding(.trailing, DS.Space.wide)
            }
            // The Summary tab's Write again and Copy sit by its words (5B), not here.
            if !showsSummary {
                transcriptActions
            }
        }
        .padding(.leading, DS.Space.rowPadX)
        .padding(.trailing, DS.Space.snug)
        .frame(height: DS.Material.transcriptBarHeight)
        .background(DS.Color.editorFill)
        .overlay(alignment: .bottom) { CardDivider() }
    }

    @ViewBuilder
    private var transcriptActions: some View {
        TranscribeAgainMenu(current: meeting.language ?? .english, isBusy: redoProgress != nil) { language in
            redoLanguage = language
        }
        .padding(.trailing, DS.Space.snug)
        if hasSummary {
            // Two icons once the tabs take the room (4A's narrow bar).
            IconPair(
                first: (didCopy ? "checkmark" : "copy", "Copy (.md)", copyTranscript),
                second: ("download", "Show the .md in Finder", showTranscript))
        } else {
            copyAndDownload
        }
    }

    private var copyAndDownload: some View {
            EqualWidthPair {
                PairButton(icon: didCopy ? "checkmark" : "copy", title: didCopy ? "Copied" : "Copy", format: didCopy ? nil : "(.md)") {
                    copyTranscript()
                }
                PairButton(icon: "download", title: "Download", format: "(.md)", hasLeadingRule: true, action: showTranscript)
            }
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(DS.Color.border, lineWidth: DS.Border.hairline))
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control))
    }

    private func showTranscript() {
        if let file = meeting.transcriptURL { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    private func copySummary() {
        guard let summary = meeting.summary else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary.markdown, forType: .string)
        didCopy = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DS.Motion.statusHold))
            didCopy = false
        }
    }

    private func summaryBody(isNarrow: Bool) -> some View {
        MeetingSummaryBody(
            summary: shownSummary, isWriting: isSummarizing, failure: summaryFailure, isNarrow: isNarrow,
            onPlay: { time in
                if let played = meeting.playbackURL { player.play(played, from: time) }
            },
            onTryAgain: summarize,
            didCopy: didCopy,
            onWriteAgain: summarize,
            onStop: { summaries.stop(meeting) },
            onCopy: copySummary)
    }

    /// The file itself, so what lands on the clipboard is exactly the .md.
    private func copyTranscript() {
        guard let file = meeting.transcriptURL, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        didCopy = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DS.Motion.statusHold))
            didCopy = false
        }
    }

    // MARK: The transcript

    @ViewBuilder
    private var transcript: some View {
        if let redoProgress {
            HStack(spacing: DS.Space.base) {
                Text("Transcribing")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.inkSecondary)
                ProgressLine(fraction: redoProgress)
                Spacer(minLength: 0)
            }
            .padding(.leading, DS.Material.transcriptTimeColumn + DS.Space.rowPadX)
            .padding(.vertical, DS.Space.rowPadY)
        } else if shownLines.isEmpty {
            EmptyCardBody("No words in this recording", detail: "SigmaFlow didn\u{2019}t hear anyone speak.")
        } else if isSnapshotting {
            lines(Array(shownLines.prefix(DS.Material.snapshotRows * 2)))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    lines(shownLines)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollEdgeFade()
                .frame(maxHeight: listHeight > 0 ? listHeight : nil)
                // The line playing is always kept in view (4A).
                .onChange(of: playingRow) { _, row in
                    guard let row, !player.isPaused else { return }
                    withAnimation(DS.Motion.follow) { proxy.scrollTo(row, anchor: DS.Material.playingLineAnchor) }
                }
                .onAppear {
                    if let focusRow, focusRow < shownLines.count {
                        proxy.scrollTo(focusRow, anchor: .center)
                        return
                    }
                    guard let first = meeting.lines.firstIndex(where: isHit) else { return }
                    proxy.scrollTo(first, anchor: .top)
                }
            }
        }
    }

    private func lines(_ lines: [MeetingLine]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                TranscriptRow(
                    line: line, folder: meeting.folder, query: trimmedQuery,
                    isFaded: fadesMisses && !isHit(line),
                    isFocused: index == focusRow,
                    isPlaying: index == playingRow,
                    removed: removedPicture?.path,
                    canPlay: meeting.playbackURL != nil && !isCovered && !isAsking && redoLanguage == nil && heardRow == nil,
                    onPlay: {
                        if let played = meeting.playbackURL { player.play(played, from: line.start) }
                    },
                    onDelete: onDeletePicture,
                    onUndo: { library.undoPicture() },
                    canChange: removedPicture == nil && redoProgress == nil,
                    isEditing: index == editingRow,
                    draft: $draft,
                    onEdit: {
                        draft = line.text
                        fix = nil
                        editingRow = index
                        // The sound stops while a line is changed (Gokul, 3 Dec 2026); the
                        // first click of the double click had started it.
                        if isLoaded, !player.isPaused { player.pause() }
                    },
                    onSave: { save(index) },
                    onCancel: { editingRow = nil },
                    onSplit: { first, second in split(index, first: first, second: second) },
                    showsHeard: index == heardRow,
                    onPencilHover: { inside in
                        if inside { heardRow = index }
                        pointHeard(.pencil, inside)
                    },
                    undoChange: justChanged?.row == index ? { undoChange() } : nil,
                    speakers: meeting.speakerLabels,
                    onSpeaker: { moveSpeaker(index, to: $0) },
                    fix: fix?.row == index ? fix.map { ($0.fix, $0.lines) } : nil,
                    onFixPlay: { time in
                        if let played = meeting.playbackURL { player.play(played, from: time) }
                    },
                    onFixDone: { ticked in
                        if let fix, !ticked.isEmpty {
                            library.change(meeting, rows: TranscriptFixes.apply(fix.fix, ticked: ticked, to: fix.lines))
                        }
                        fix = nil
                    })
                    .id(index)
                if index < lines.count - 1 { CardDivider() }
            }
        }
    }

    /// The only way to delete the whole meeting, at the card's foot. Its folder sits at the
    /// left, as every list's does, down to this recording's own.
    private var footer: some View {
        FaintDelete(title: "Delete \(library.noun)", leading: { PathBar(folder: meeting.folder) }, action: onDelete)
    }

    // MARK: Changing it

    /// The line saved into the .md; when what changed was a word that is elsewhere in the
    /// meeting too, its other places are offered, nothing ticked (1C).
    private func save(_ index: Int) {
        guard editingRow == index, meeting.lines.indices.contains(index) else { return }
        editingRow = nil
        let old = meeting.lines[index]
        let typed = draft
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !typed.isEmpty, typed != old.text else { return }
        var line = old
        line.text = typed
        var lines = meeting.lines
        lines[index] = line
        library.change(meeting, rows: [index: line])
        offerUndo(index, before: old)
        guard let change = TranscriptFixes.change(from: old.text, to: typed) else { return }
        let places = TranscriptFixes.places(of: change.old, in: lines)
        if !places.isEmpty {
            fix = (index, WordFix(old: change.old, new: change.new, places: places), lines)
        }
    }

    /// The line cut in two at the cursor (3 Split a line). Both halves keep its speaker; the
    /// second's time is heard again (`MeetingLibrary.split`).
    private func split(_ index: Int, first: String, second: String) {
        guard editingRow == index else { return }
        editingRow = nil
        fix = nil
        justChanged = nil
        library.split(meeting, row: index, first: first, second: second)
    }

    /// The line given to another speaker, or to a new one, which adds to the Speakers count.
    private func moveSpeaker(_ index: Int, to speaker: String) {
        guard meeting.lines.indices.contains(index), meeting.lines[index].speaker != speaker else { return }
        var line = meeting.lines[index]
        line.speaker = speaker
        let isNew = !meeting.speakerLabels.contains(speaker)
        library.change(meeting, rows: [index: line], speakers: isNew ? meeting.speakerCount + 1 : nil)
        offerUndo(index, before: meeting.lines[index])
    }

    // MARK: Your changes (5 Dec 2026, Paper Explorations 5.1 to 5.4)

    enum HeardPointer { case pencil, card }

    /// Every changed line, as a mark on the player's track.
    private var changeMarks: [PlayerControls.ChangeMark] {
        meeting.lines.filter { $0.heard != nil }.map { .init(time: $0.start, speaker: $0.speaker, text: $0.text) }
    }

    /// The pointer onto or off the pencil or the card: the card closes only once it has been
    /// off both for `peekLinger`, so it can cross the gap between them.
    private func pointHeard(_ place: HeardPointer, _ inside: Bool) {
        if inside { heardPointer.insert(place) } else { heardPointer.remove(place) }
        guard !inside else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DS.Motion.peekLinger))
            if heardPointer.isEmpty { heardRow = nil }
        }
    }

    /// The line as the engine heard it, words and speaker (5.2).
    private func putBack(_ index: Int) {
        guard meeting.lines.indices.contains(index) else { return }
        heardRow = nil
        heardPointer = []
        if justChanged?.row == index { justChanged = nil }
        library.change(meeting, rows: [index: meeting.lines[index].putBack])
    }

    /// Undo beside the pencil for `undoHold` after a line is changed (5.3).
    private func offerUndo(_ index: Int, before: MeetingLine) {
        justChanged = (index, before)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DS.Motion.undoHold))
            if justChanged?.row == index, justChanged?.before == before { justChanged = nil }
        }
    }

    /// The line as it was before the last change; what was heard stays kept, so a line changed
    /// twice keeps its pencil.
    private func undoChange() {
        guard let justChanged, meeting.lines.indices.contains(justChanged.row) else { return }
        self.justChanged = nil
        library.change(meeting, rows: [justChanged.row: justChanged.before])
    }
}

private struct TranscriptRow: View {
    let line: MeetingLine
    /// The meeting's folder, which its photos' paths are inside.
    let folder: URL
    let query: String
    let isFaded: Bool
    /// The row a search moment opened the transcript at.
    var isFocused = false
    /// The sound is in this row, playing or paused.
    var isPlaying = false
    /// The picture just deleted, drawn as Undo where it was.
    let removed: String?
    /// A click anywhere on the row plays from its time (5B); a drag still selects words.
    var canPlay = false
    var onPlay: @MainActor () -> Void = {}
    let onDelete: (_ path: String, _ time: Double, _ isScreenshot: Bool) -> Void
    let onUndo: () -> Void
    /// The line can be changed by hand: not while a picture's Undo shows or it is being heard again.
    var canChange = false
    var isEditing = false
    var draft: Binding<String> = .constant("")
    var onEdit: () -> Void = {}
    var onSave: () -> Void = {}
    var onCancel: () -> Void = {}
    var onSplit: (_ first: String, _ second: String) -> Void = { _, _ in }
    /// This changed line's As heard card is open (5.2): its pencil reports where it is.
    var showsHeard = false
    var onPencilHover: (Bool) -> Void = { _ in }
    /// Set for `undoHold` after the line is changed (5.3).
    var undoChange: (() -> Void)? = nil
    var speakers: [String] = []
    var onSpeaker: (String) -> Void = { _ in }
    /// A word fixed here whose other places are offered.
    var fix: (fix: WordFix, lines: [MeetingLine])?
    var onFixPlay: (Double) -> Void = { _ in }
    var onFixDone: (Set<WordFix.Place>) -> Void = { _ in }
    @Environment(\.isSnapshotting) private var isSnapshotting

    private func time(_ path: String) -> Double {
        MeetingNaming.photoTime((path as NSString).lastPathComponent) ?? line.start
    }

    @ViewBuilder
    private func picture(_ path: String, isScreenshot: Bool) -> some View {
        if path == removed {
            PictureUndo(isScreenshot: isScreenshot, action: onUndo)
        } else {
            PhotoThumb(
                url: folder.appendingPathComponent(path), time: time(path),
                side: .rightOfPicture, isScreenshot: isScreenshot,
                onDelete: { onDelete(path, time(path), isScreenshot) })
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // The time, and under it any photos live notes took while the row was spoken.
            VStack(alignment: .leading, spacing: DS.Space.snug) {
                Text("[\(MeetingNaming.clock(line.start))]")
                    .font(DS.Font.mono)
                    .foregroundStyle(isPlaying ? DS.Color.ink : DS.Color.dim)
                ForEach(line.photos, id: \.self) { path in
                    picture(path, isScreenshot: false)
                }
            }
            .frame(width: DS.Material.transcriptTimeColumn, alignment: .leading)
            words
            Spacer(minLength: 0)
            changed
        }
        .padding(.horizontal, DS.Space.rowPadX)
        .padding(.vertical, DS.Space.rowPadY)
        .background(isFocused || isPlaying || isEditing ? DS.Color.selectedFill : Color.clear)
        .background {
            // Not on a row whose Undo is showing: clicking Undo shouldn't also play. Not in a
            // snapshot run: the renderer paints AppKit views as its stand-in. Not while the
            // line is open: a click there places the cursor. A double click opens it (2A).
            if canPlay, !isSnapshotting, !hasUndo, undoChange == nil, !isEditing {
                ClickArea(showsHand: true, onDoubleClick: doubleClick, onClick: onPlay)
            }
        }
        .opacity(isFaded ? DS.Material.searchFadeOpacity : 1)
        .popover(isPresented: showsFix, arrowEdge: .bottom) { fixPanel }
    }

    /// The speaker, then the words, or the line open to be changed.
    private var words: some View {
        VStack(alignment: .leading, spacing: DS.Space.tight) {
            // A screenshot row: the picture where the words go.
            ForEach(line.screens, id: \.self) { path in
                picture(path, isScreenshot: true)
            }
            if let speaker = line.speaker { speakerLabel(speaker) }
            if !line.isScreenshot {
                if isEditing {
                    LineEditor(draft: draft, onSave: onSave, onCancel: onCancel, onSplit: onSplit)
                } else {
                    Text(underlined(line.text))
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A line changed by hand carries a pencil at its right end, where the line's edits are,
    /// not beside the speaker, which would read as the name changed (Gokul, 3 Dec 2026). The
    /// pointer on it opens what was heard (5.2); just after the change, Undo sits beside it.
    @ViewBuilder
    private var changed: some View {
        if line.heard != nil || undoChange != nil {
            HStack(spacing: DS.Space.snug) {
                if let undoChange {
                    AppButton(title: "Undo", kind: .secondary, compact: true, action: undoChange)
                        .fixedSize()
                }
                if line.heard != nil, !isEditing {
                    CarbonIcon(name: "edit", size: DS.Control.iconSizeTiny)
                        .foregroundStyle(showsHeard ? DS.Color.ink : DS.Color.inkSecondary)
                        .padding(DS.Space.tight)
                        .contentShape(Rectangle())
                        .onHover(perform: onPencilHover)
                        .anchorPreference(key: HeardAnchor.self, value: .bounds) { showsHeard ? $0 : nil }
                }
            }
            .padding(.leading, DS.Space.base)
        }
    }

    /// A name reads the same as a number (Gokul, 14 Oct 2026, 2B). It is a menu: who said it
    /// can be changed (3A).
    @ViewBuilder
    private func speakerLabel(_ speaker: String) -> some View {
        if canChange, !isSnapshotting, speakers.contains(speaker) {
            SpeakerMenu(current: speaker, speakers: speakers, onPick: onSpeaker)
        } else {
            Eyebrow(speaker, color: DS.Color.dim)
        }
    }

    private var doubleClick: (@MainActor () -> Void)? {
        guard canChange, !line.isScreenshot else { return nil }
        let edit = onEdit
        return { edit() }
    }

    private var showsFix: Binding<Bool> {
        let done = onFixDone
        return Binding(get: { fix != nil }, set: { if !$0 { done([]) } })
    }

    @ViewBuilder
    private var fixPanel: some View {
        if let fix {
            WordFixPanel(fix: fix.fix, lines: fix.lines, onPlay: onFixPlay, onLeave: { onFixDone([]) }, onChange: onFixDone)
        }
    }

    private var hasUndo: Bool {
        guard let removed else { return false }
        return line.photos.contains(removed) || line.screens.contains(removed)
    }

    /// The searched word underlined wherever it appears, ignoring case.
    private func underlined(_ text: String) -> AttributedString {
        guard !query.isEmpty else { return AttributedString(text) }
        var out = AttributedString()
        var rest = text[...]
        while let match = rest.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            out.append(AttributedString(String(rest[..<match.lowerBound])))
            var word = AttributedString(String(rest[match]))
            word.underlineStyle = Text.LineStyle(pattern: .solid)
            out.append(word)
            rest = rest[match.upperBound...]
        }
        out.append(AttributedString(String(rest)))
        return out
    }
}

// MARK: - Transcribe again

/// A ghost on the bar: no border and no fill until the pointer is on it, quieter than the
/// pair beside it. The menu under it has the two ways to hear a meeting, with a check
/// against the one this transcript was heard as; picking the other redoes it.
private struct TranscribeAgainMenu: View {
    let current: MeetingLanguage
    let isBusy: Bool
    let onPick: (MeetingLanguage) -> Void

    @State private var isHovering = false

    var body: some View {
        Menu {
            Picker("", selection: Binding(get: { current }, set: { if $0 != current { onPick($0) } })) {
                ForEach(MeetingLanguage.allCases, id: \.self) { language in
                    Text(language.label).tag(language)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: DS.Control.iconGap) {
                CarbonIcon(name: "renew", size: DS.Control.iconSizeTiny)
                Text(isBusy ? "Transcribing" : "Transcribe again")
            }
            .font(DS.Font.caption)
            .foregroundStyle(isHovering && !isBusy ? DS.Color.ink : DS.Color.inkSecondary)
            .padding(.horizontal, DS.Control.padXQuiet)
            .frame(height: DS.Control.height - DS.Space.tight)
            .background(
                isHovering && !isBusy ? DS.Color.hoverFill : Color.clear,
                in: RoundedRectangle(cornerRadius: DS.Radius.control))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(isBusy)
        .onHover { isHovering = $0 }
        .handCursor()
    }
}

// MARK: - The joined pair

/// Two buttons side by side, each as wide as the wider one (Gokul: "the button with less
/// content takes the size of the bigger one").
private struct EqualWidthPair: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = sizes.map(\.width).max() ?? 0
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: width * CGFloat(subviews.count), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width / CGFloat(max(1, subviews.count))
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * width, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// One half of the pair: quieter than an AppButton, so the pair reads as part of the bar.
/// The speakers under the title, in the order they first speak. Click one to type a name, in
/// the box every edit in place draws, sized to the chip so nothing beside it moves, with Cancel
/// and Save after the last chip (11D, 10 Dec 2026). Return or Save puts the name on every line
/// of that speaker, Esc, Cancel or clicking away leaves it, and an empty name goes back to the
/// number.
private struct SpeakerRow: View {
    let labels: [String]
    let onRename: (_ old: String, _ new: String) -> Void

    @State private var editing: String?
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: DS.Space.snug) {
            ForEach(labels, id: \.self) { label in
                if editing == label {
                    field(for: label)
                } else {
                    SpeakerChip(label: label) {
                        draft = MeetingNaming.isNumberedSpeaker(label) ? "" : label
                        editing = label
                    }
                }
            }
            if let editing {
                EditActions(onCancel: { self.editing = nil }, onSave: { save(editing) })
            }
        }
    }

    /// As wide as the chip it stands in for (its words, the pencil's room), growing as a
    /// longer name is typed.
    private func field(for label: String) -> some View {
        HStack(spacing: DS.Control.iconGap) {
            Text(draft.count > label.count ? draft : label)
                .lineLimit(1)
                .hidden()
                .overlay(alignment: .leading) {
                    TextField(label, text: $draft)
                        .textFieldStyle(.plain)
                        .foregroundStyle(DS.Color.ink)
                        .focused($isFocused)
                        .onSubmit { save(label) }
                        .onExitCommand { editing = nil }
                        .padding(.leading, -DS.Material.fieldTextInset)
                }
            Color.clear.frame(width: DS.Control.iconSizeTiny, height: DS.Control.iconSizeTiny)
        }
        .font(DS.Font.caption)
        // The chip's own height, the box's padding inside it.
        .frame(height: DS.Control.height - DS.Space.tight - 2 * DS.Material.editBoxPadY)
        .editBox(radius: DS.Radius.chip, outset: false)
        .onAppear { isFocused = true }
        .onChange(of: isFocused) { _, focused in
            if !focused, editing == label { editing = nil }
        }
    }

    private func save(_ label: String) {
        guard editing == label else { return }
        editing = nil
        onRename(label, draft)
    }
}

private struct SpeakerChip: View {
    let label: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Control.iconGap) {
                Text(label)
                CarbonIcon(name: "edit", size: DS.Control.iconSizeTiny)
                    .opacity(isHovering ? 1 : DS.Material.searchFadeOpacity)
            }
            .font(DS.Font.caption)
            .foregroundStyle(isHovering ? DS.Color.ink : DS.Color.inkSecondary)
            .padding(.horizontal, DS.Control.padXQuiet)
            .frame(height: DS.Control.height - DS.Space.tight)
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.chip)
                    .strokeBorder(isHovering ? DS.Color.borderStrong : DS.Color.border, lineWidth: DS.Border.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct PairButton: View {
    let icon: String
    let title: String
    let format: String?
    var hasLeadingRule = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Control.iconGap) {
                CarbonIcon(name: icon, size: DS.Control.iconSizeTiny)
                Text(title)
                if let format { Text(format).foregroundStyle(DS.Color.dim) }
            }
            .font(DS.Font.caption)
            .foregroundStyle(isHovering ? DS.Color.ink : DS.Color.inkSecondary)
            .padding(.horizontal, DS.Control.padX)
            .frame(maxWidth: .infinity)
            .frame(height: DS.Control.height - DS.Space.tight)
            .background(isHovering ? DS.Color.hoverFill : Color.clear)
            .overlay(alignment: .leading) {
                if hasLeadingRule {
                    Rectangle().fill(DS.Color.border).frame(width: DS.Border.hairline)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .handCursor()
    }
}

/// Copy and Download as two icons, joined like the pair, once the summary's tabs take the bar's
/// room; a second of nil is Copy alone.
private struct IconPair: View {
    let first: (icon: String, help: String, action: () -> Void)
    let second: (icon: String, help: String, action: () -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            IconPairButton(icon: first.icon, help: first.help, action: first.action)
            if let second {
                Rectangle().fill(DS.Color.border).frame(width: DS.Border.hairline)
                IconPairButton(icon: second.icon, help: second.help, action: second.action)
            }
        }
        .fixedSize()
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(DS.Color.border, lineWidth: DS.Border.hairline))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control))
    }
}

private struct IconPairButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            CarbonIcon(name: icon, size: DS.Control.iconSizeTiny)
                .foregroundStyle(isHovering ? DS.Color.ink : DS.Color.inkSecondary)
                .frame(width: DS.Material.iconPairWidth, height: DS.Control.height - DS.Space.tight)
                .background(isHovering ? DS.Color.hoverFill : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovering = $0 }
        .handCursor()
    }
}


// MARK: - Your changes

/// Where an open As heard card's pencil is, for the card drawn over the whole transcript.
struct HeardAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// What a changed line was heard as, under its pencil (5.2, 5 Dec 2026): the words that
/// differ from the line as it stands underlined, the speaker when the line was moved, and
/// Put back.
private struct HeardCard: View {
    let line: MeetingLine
    let heard: MeetingLine.Heard
    let onPutBack: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.wide) {
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                Eyebrow("As heard", color: DS.Color.dim)
                if heard.speaker != line.speaker, let speaker = heard.speaker {
                    Eyebrow(speaker, color: DS.Color.inkSecondary)
                }
                Text(Self.marked(heard.text, against: line.text))
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            AppButton(title: "Put back", kind: .secondary, icon: "reset", compact: true, action: onPutBack)
                .fixedSize()
        }
        .padding(DS.Space.roomy)
        .frame(width: DS.Material.heardCardWidth, alignment: .leading)
        .background(DS.Color.questionFill, in: RoundedRectangle(cornerRadius: DS.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(DS.Color.borderStrong, lineWidth: DS.Border.hairline))
        .shadow(color: DS.Shadow.hud.color, radius: DS.Shadow.hud.radius, x: DS.Shadow.hud.x, y: DS.Shadow.hud.y)
    }

    /// `heard` with each word the line no longer has underlined and in full ink: the words
    /// the two share in order (their longest common run) stay plain.
    static func marked(_ heard: String, against now: String) -> AttributedString {
        let old = heard.split(separator: " ").map(String.init)
        let new = now.split(separator: " ").map(String.init)
        let key: (String) -> String = { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        // Longest common subsequence, by words.
        var table = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                table[i][j] = key(old[i]) == key(new[j]) ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var kept = Set<Int>()
        var i = 0, j = 0
        while i < old.count, j < new.count {
            if key(old[i]) == key(new[j]) { kept.insert(i); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        var out = AttributedString()
        for (index, word) in old.enumerated() {
            if index > 0 { out.append(AttributedString(" ")) }
            var piece = AttributedString(word)
            if !kept.contains(index) {
                piece.underlineStyle = Text.LineStyle(pattern: .solid)
                piece.foregroundColor = DS.Color.ink
            }
            out.append(piece)
        }
        return out
    }
}
