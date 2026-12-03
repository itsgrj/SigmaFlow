import SwiftUI

// Changing a meeting's transcript by hand (Gokul, 3 Dec 2026; Paper Explorations, "Meeting
// transcript: fix words, speakers, summary", picks 1C 2A 3A). A double click opens a line;
// when what changed was a word, its other places are offered with nothing ticked; a line's
// speaker is a menu. Every change goes into the .md through `MeetingLibrary.change`.

/// The line being changed, in place, with Cancel and Save under it. Return saves and Esc
/// cancels; Option-Return is a new line, which the .md writes as a space.
struct LineEditor: View {
    @Binding var draft: String
    let onSave: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: DS.Space.snug) {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .focused($isFocused)
                .onSubmit(onSave)
                .onExitCommand(perform: onCancel)
                .padding(.horizontal, DS.Control.padXQuiet)
                .padding(.vertical, DS.Material.lineEditorPadY)
                .background(DS.Color.controlFill, in: RoundedRectangle(cornerRadius: DS.Radius.control))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .strokeBorder(DS.Color.focusRing, lineWidth: DS.Border.hairline))
                .padding(.leading, -DS.Control.padXQuiet - DS.Border.hairline)
            HStack(spacing: DS.Space.snug) {
                AppButton(title: "Cancel", kind: .secondary, compact: true, action: onCancel)
                AppButton(title: "Save", kind: .inverted, compact: true, action: onSave)
            }
            .focusEffectDisabled()
        }
        .onAppear { isFocused = true }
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
