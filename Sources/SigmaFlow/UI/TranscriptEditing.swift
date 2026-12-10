import AppKit
import SwiftUI

// Changing a meeting's transcript by hand (Gokul, 3 Dec 2026; Paper Explorations, "Meeting
// transcript: fix words, speakers, summary", picks 1C 2A 3A, and 3 Split a line). A double
// click opens a line; when what changed was a word, its other places are offered with
// nothing ticked; a line's speaker is a menu; Split here over the cursor cuts a line in two.
// Every change goes into the .md through `MeetingLibrary.change` or `split`.

// MARK: One look for every edit made in place

// 10 Dec 2026, Paper Explorations "Double-click to edit: one look everywhere", pick 11D
// (Gokul): a title opened by a double click showed only a cursor, while a line got a box and
// buttons. Now every place you change words where they stand (a meeting's title in the list
// and on its transcript, a line, a speaker's name) draws `editBox` around the words and
// `EditActions` beside them, and ends the same way: Return or Save keeps it, Esc or Cancel
// puts it back.

extension View {
    /// The box an edit in place draws: the control fill and the focus ring's hairline. With
    /// `outset` it is drawn outside the words, so they stay exactly where they were drawn and
    /// the row keeps its height; without, it fills the frame it is given (a speaker's chip).
    func editBox(radius: CGFloat = DS.Radius.control, outset: Bool = true) -> some View {
        let x = DS.Control.padXQuiet, y = DS.Material.editBoxPadY
        return padding(.horizontal, x)
            .padding(.vertical, y)
            .background(DS.Color.controlFill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(DS.Color.focusRing, lineWidth: DS.Border.hairline))
            .padding(.leading, outset ? -x - DS.Border.hairline : 0)
            .padding(.trailing, outset ? -x : 0)
            .padding(.vertical, outset ? -y : 0)
    }
}

/// Cancel and Save, the same beside every edit made in place. They never take the keyboard:
/// pressing one must not first end the edit through the field losing its focus (a title
/// saves on a click away, so Cancel would have saved).
struct EditActions: View {
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.snug) {
            AppButton(title: "Cancel", kind: .secondary, compact: true, action: onCancel)
                .focusable(false)
            AppButton(title: "Save", kind: .inverted, compact: true, action: onSave)
                .focusable(false)
        }
        .focusEffectDisabled()
        .fixedSize()
    }
}

/// A title being changed: its words, and how the change ends. Shared by the field and by
/// `EditActions` wherever the row puts them; it ends once, by whichever comes first: Return,
/// Esc, Save, Cancel or a click away.
@MainActor @Observable
final class InPlaceEdit {
    var draft: String
    let initial: String
    @ObservationIgnored private let onSave: (String) -> Void
    @ObservationIgnored private let onCancel: () -> Void
    @ObservationIgnored private var isDone = false

    init(_ text: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        draft = text
        initial = text
        self.onSave = onSave
        self.onCancel = onCancel
    }

    func save() {
        guard !isDone else { return }
        isDone = true
        onSave(draft)
    }

    func cancel() {
        guard !isDone else { return }
        isDone = true
        onCancel()
    }

    /// A click anywhere else keeps what was typed, as in Finder.
    func leave() {
        if draft == initial { cancel() } else { save() }
    }
}

/// The title typed where it is drawn, in its own font, inside the box. `NSTextField` draws
/// its text `DS.Material.fieldTextInset` in from its edge, so it starts that far left; a
/// hidden copy of the words sizes the box to them, so it grows as you type and, when the row
/// runs out of room, stops there and scrolls. An empty title takes the meeting back to its
/// plain name.
struct InPlaceTitleField: View {
    let edit: InPlaceEdit
    let font: Font
    var color: Color = DS.Color.ink

    @FocusState private var isFocused: Bool

    private static let prompt = "Add a title"

    var body: some View {
        @Bindable var edit = edit
        Text(edit.draft.isEmpty ? Self.prompt : edit.draft)
            .font(font)
            .lineLimit(1)
            .padding(.trailing, DS.Material.fieldTextInset)
            .hidden()
            .overlay(alignment: .topLeading) {
                TextField(Self.prompt, text: $edit.draft)
                    .textFieldStyle(.plain)
                    .font(font)
                    .foregroundStyle(color)
                    .focused($isFocused)
                    .onSubmit { edit.save() }
                    .onExitCommand { edit.cancel() }
                    .padding(.leading, -DS.Material.fieldTextInset)
            }
            .editBox()
            .onAppear { isFocused = true }
            .onChange(of: isFocused) { was, now in
                if was && !now { edit.leave() }
            }
    }
}

/// The line being changed, in place, with Cancel and Save under it. Return saves and Esc
/// cancels; Option-Return is a new line, which the .md writes as a space. With the cursor put
/// between two words (a click or the arrows, not typing), Split here floats over it.
struct LineEditor: View {
    @Binding var draft: String
    let onSave: () -> Void
    let onCancel: () -> Void
    /// The line cut at the cursor: the words before it and the words after.
    var onSplit: ((_ first: String, _ second: String) -> Void)?

    @FocusState private var isFocused: Bool
    @State private var caret: CaretTracker.Caret?

    var body: some View {
        // The box is drawn outside the words, so the buttons keep its depth below them too.
        VStack(alignment: .trailing, spacing: DS.Space.snug + DS.Material.editBoxPadY) {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .focused($isFocused)
                .onSubmit(onSave)
                .onExitCommand(perform: onCancel)
                .background { if onSplit != nil { CaretTracker { caret = $0 } } }
                .overlay(alignment: .topLeading) { splitHere }
                .editBox()
            EditActions(onCancel: onCancel, onSave: onSave)
        }
        .onAppear { isFocused = true }
    }

    /// Centred over the cursor, just above its line.
    @ViewBuilder
    private var splitHere: some View {
        if let onSplit, isFocused, let caret, let halves = LineSplit.halves(of: draft, at: caret.offset) {
            AppButton(title: "Split here", kind: .inverted, icon: "cut", compact: true) {
                onSplit(halves.first, halves.second)
            }
            .shadow(color: DS.Shadow.window.color, radius: DS.Shadow.window.radius, x: DS.Shadow.window.x, y: DS.Shadow.window.y)
            .fixedSize()
            .alignmentGuide(.leading) { $0.width / 2 - caret.rect.midX }
            .alignmentGuide(.top) { $0.height + DS.Space.tight - caret.rect.minY }
            .focusEffectDisabled()
        }
    }
}

/// Where the cursor is in the text field it sits behind, in that field's own coordinates.
/// SwiftUI says nothing about a text field's cursor, so this asks the field editor, the
/// window's first responder while the field is being typed in. A selection, or a cursor that
/// just moved because something was typed, is no cursor: Split here waits for a click or an
/// arrow key, so it doesn't follow every letter typed.
struct CaretTracker: NSViewRepresentable {
    struct Caret {
        /// UTF-16, as the field editor counts.
        var offset: Int
        var rect: CGRect
    }

    let onChange: (Caret?) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: (Caret?) -> Void = { _ in }
        private var observer: NSObjectProtocol?
        private var lastText: String?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
            ) { [weak self] note in
                let textView = note.object as? NSTextView
                MainActor.assumeIsolated { self?.selectionChanged(textView) }
            }
        }

        private func selectionChanged(_ textView: NSTextView?) {
            guard let textView, let window, textView.window === window, window.firstResponder === textView,
                  bounds.intersects(convert(textView.bounds, from: textView)) else { return }
            let text = textView.string
            let typed = lastText.map { $0 != text } ?? false
            lastText = text
            let range = textView.selectedRange()
            guard range.length == 0, !typed else { return onChange(nil) }
            var actual = NSRange()
            let onScreen = textView.firstRect(forCharacterRange: range, actualRange: &actual)
            onChange(Caret(offset: range.location, rect: convert(window.convertFromScreen(onScreen), from: nil)))
        }
    }
}

/// Who said a line, as a menu: the meeting's speakers, the current one ticked, and New
/// speaker. Picking one moves the line; the row plays as it is clicked, so you hear who it is.
struct SpeakerMenu: View {
    let current: String
    let speakers: [String]
    let onPick: (String) -> Void

    @State private var isHovering = false

    /// The first number nobody is using.
    private var newSpeaker: String {
        var number = speakers.count + 1
        while speakers.contains(MeetingNaming.speaker(number)) { number += 1 }
        return MeetingNaming.speaker(number)
    }

    var body: some View {
        Menu {
            Picker("", selection: Binding(get: { current }, set: { if $0 != current { onPick($0) } })) {
                ForEach(speakers, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("New speaker") { onPick(newSpeaker) }
        } label: {
            HStack(spacing: DS.Space.tight) {
                Eyebrow(current, color: isHovering ? DS.Color.ink : DS.Color.dim)
                CarbonIcon(name: "chevron--down", size: DS.Material.speakerChevron)
                    .foregroundStyle(DS.Color.ink)
                    .opacity(isHovering ? 1 : 0)
            }
            .padding(.horizontal, DS.Space.tight)
            .background(isHovering ? DS.Color.hoverFill : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.chip))
            .padding(.leading, -DS.Space.tight)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .handCursor()
    }
}

/// "Change these to Pylot too?": the other places the old word is, each with its time, the
/// words around it, a tick box, and Play to hear which it was. Nothing is ticked to begin.
struct WordFixPanel: View {
    let fix: WordFix
    /// The lines as they were when the word was fixed; the places point into them.
    let lines: [MeetingLine]
    let onPlay: (_ time: Double) -> Void
    let onLeave: () -> Void
    let onChange: (Set<WordFix.Place>) -> Void

    @State private var ticked: Set<WordFix.Place> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Change these to \(fix.new) too?")
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .padding(DS.Space.roomy)
            CardDivider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(fix.places.enumerated()), id: \.element.id) { index, place in
                        row(place)
                        if index < fix.places.count - 1 { CardDivider() }
                    }
                }
            }
            .scrollEdgeFade()
            .frame(maxHeight: DS.Material.fixPanelListHeight)
            .fixedSize(horizontal: false, vertical: true)
            CardDivider()
            HStack(spacing: DS.Space.snug) {
                Button { ticked = Set(fix.places) } label: {
                    Text("Tick all").font(DS.Font.caption).foregroundStyle(DS.Color.dim)
                }
                .buttonStyle(.plain)
                .handCursor()
                Spacer(minLength: 0)
                AppButton(title: "Leave them", kind: .secondary, action: onLeave)
                AppButton(title: ticked.isEmpty ? "Change" : "Change \(ticked.count)", kind: .inverted, isEnabled: !ticked.isEmpty) {
                    onChange(ticked)
                }
            }
            .padding(DS.Space.base)
            .padding(.horizontal, DS.Space.tight)
        }
        .frame(width: DS.Material.fixPanelWidth)
        .background(DS.Color.questionFill)
        // A popover hands its first button the keyboard focus, and macOS draws a thick blue
        // ring round it (Gokul, 3 Dec 2026). Nothing here is reached by keyboard.
        .focusEffectDisabled()
    }

    private func row(_ place: WordFix.Place) -> some View {
        let words = TranscriptFixes.context(of: place, in: lines)
        let isOn = ticked.contains(place)
        return HStack(spacing: DS.Space.base) {
            TickBox(isOn: isOn)
            Button { onPlay(lines[place.row].start) } label: {
                CarbonIcon(name: "play", size: DS.Control.iconSizeTiny)
                    .foregroundStyle(DS.Color.inkSecondary)
                    .frame(width: DS.Material.fixPlay, height: DS.Material.fixPlay)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            Text("[\(MeetingNaming.clock(lines[place.row].start))]")
                .font(DS.Font.mono)
                .foregroundStyle(DS.Color.dim)
            (Text(words.before).foregroundStyle(DS.Color.dim)
                + Text(words.word).foregroundStyle(DS.Color.ink)
                + Text(words.after).foregroundStyle(DS.Color.dim))
                .font(DS.Font.caption)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.roomy)
        .padding(.vertical, DS.Space.snug)
        .contentShape(Rectangle())
        .onTapGesture {
            if isOn { ticked.remove(place) } else { ticked.insert(place) }
        }
        .handCursor()
    }
}

/// A question before something that can't be undone, in the delete question's look: Cancel
/// is the default for Return and Esc.
struct AskFirstQuestion: View {
    let title: String
    let detail: String
    let confirm: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ZStack {
            DS.Color.questionVeil
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)
            VStack(alignment: .leading, spacing: DS.Space.base) {
                Text(title)
                    .font(DS.Font.rowTitleLarge)
                    .foregroundStyle(DS.Color.ink)
                Text(detail)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.snug) {
                    Spacer(minLength: 0)
                    AppButton(title: "Cancel", kind: .inverted, action: onCancel)
                        .keyboardShortcut(.defaultAction)
                    AppButton(title: confirm, kind: .secondary, action: onConfirm)
                }
                .padding(.top, DS.Space.tight)
            }
            .padding(DS.Material.questionPad)
            .frame(width: DS.Material.askFirstWidth, alignment: .leading)
            .background(DS.Color.questionFill)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card).strokeBorder(DS.Color.borderStrong, lineWidth: DS.Border.hairline))
            .shadow(color: DS.Shadow.window.color, radius: DS.Shadow.window.radius, x: DS.Shadow.window.x, y: DS.Shadow.window.y)
            Button("", action: onCancel).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
        }
        .focusEffectDisabled()
    }
}
