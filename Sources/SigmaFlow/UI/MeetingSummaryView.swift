import SwiftUI

/// The Summary tab's page (Paper Explorations, "Meeting transcript", 4B; beside a filmed
/// meeting's video, 4A): the sentence or two, then Decided, To do and Worth knowing, each point
/// with the time it came from, which plays from there. While it writes it shows what has come;
/// when it fails it says why and offers Try again.
///
/// Write again and Copy sit beside the paragraph's first line, at the measure's right edge
/// (pick 5B, 10 Dec 2026, Gokul: they act on these words, so they belong by them, not in the
/// bar beside the player). Each point's time is a column at that same edge (6B): at the end
/// of the sentence the times zigzagged down the page.
struct MeetingSummaryBody: View {
    let summary: MeetingSummary?
    let isWriting: Bool
    let failure: String?
    /// Beside a video: the lines column, so no time column to line up with.
    var isNarrow = false
    let onPlay: (Double) -> Void
    let onTryAgain: () -> Void
    /// Copy shows its tick for a moment after copying.
    var didCopy = false
    var onWriteAgain: () -> Void = {}
    var onStop: () -> Void = {}
    var onCopy: () -> Void = {}

    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .padding(.leading, isNarrow ? DS.Space.rowPadX : DS.Material.transcriptTimeColumn + DS.Space.rowPadX)
                .padding(.trailing, DS.Space.wide)
                .padding(.top, DS.Space.wide)
                .padding(.bottom, DS.Space.panel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollEdgeFade()
        .frame(maxHeight: height > 0 ? height : nil)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: DS.Space.wide) {
            if let failure, !isWriting {
                VStack(alignment: .leading, spacing: DS.Space.base) {
                    Text(failure)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    AppButton(title: "Try again", kind: .secondary, icon: "renew", action: onTryAgain)
                }
            } else {
                HStack(alignment: .top, spacing: DS.Space.wide) {
                    paragraph
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
                if let summary {
                    ForEach(summary.groups.filter { !$0.points.isEmpty }, id: \.title) { group in
                        VStack(alignment: .leading, spacing: DS.Space.snug) {
                            Eyebrow(group.title, color: DS.Color.dim)
                            ForEach(Array(group.points.enumerated()), id: \.offset) { _, point in
                                pointRow(point)
                            }
                        }
                    }
                    if let engine = summary.engine, !isWriting {
                        HStack(spacing: DS.Space.snug) {
                            if engine == StyleEngineChoice.claude.shortName {
                                CarbonIcon(name: "claude", size: DS.Control.iconSizeTiny)
                            }
                            Text(engine).font(DS.Font.micro)
                        }
                        .foregroundStyle(DS.Color.dim)
                    }
                }
            }
        }
        .frame(maxWidth: DS.Material.summaryMeasure, alignment: .leading)
    }

    /// Write again (Stop while it writes) and Copy, two icons level with the first line.
    private var actions: some View {
        HStack(spacing: DS.Space.tight) {
            if isWriting {
                AppButton(title: "", kind: .secondary, icon: "stop", compact: true, action: onStop)
                    .help("Stop")
            } else {
                AppButton(title: "", kind: .secondary, icon: "renew", compact: true, action: onWriteAgain)
                    .help("Write again")
                AppButton(title: "", kind: .secondary, icon: didCopy ? "checkmark" : "copy", compact: true, action: onCopy)
                    .help("Copy the summary")
                    .disabled(summary == nil)
            }
        }
        .fixedSize()
    }

    /// The sentence or two, with the writing mark at its end while it comes.
    private var paragraph: some View {
        let words = summary?.paragraph ?? ""
        return (Text(words).foregroundStyle(DS.Color.ink)
            + Text(isWriting ? (words.isEmpty ? "\u{258D}" : " \u{258D}") : "").foregroundStyle(DS.Color.dim))
            .font(isNarrow ? DS.Font.body : DS.Font.rowTitleLarge)
            .lineSpacing(DS.Material.summaryLineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The longest time in this summary ("00:00", or "0:00:00" past an hour), every digit
    /// the widest, so the time column is one width all the way down.
    private var timeTemplate: String {
        let times = summary?.groups.flatMap { $0.points.compactMap(\.time) } ?? []
        let longest = times.map(MeetingNaming.clock).max { $0.count < $1.count } ?? MeetingNaming.clock(0)
        return SteadyNumber<Text>.widest(longest)
    }

    /// The words in their own column, the time in a right-aligned one at the measure's edge,
    /// as wide as the widest time so every row's times line up.
    private func pointRow(_ point: MeetingSummary.Point) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.roomy) {
            Text(point.text)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let time = point.time {
                    Button { onPlay(time) } label: {
                        SteadyNumber(text: MeetingNaming.clock(time), font: DS.Font.mono,
                                     widest: timeTemplate, alignment: .trailing)
                            .foregroundStyle(DS.Color.dim)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                } else {
                    SteadyNumber(text: "", font: DS.Font.mono, widest: timeTemplate)
                }
            }
        }
    }
}

/// Transcript and Summary, over the card once a meeting has a summary: the two words, the
/// open one in ink with a line under it at the foot of the bar.
struct SummaryTabs: View {
    enum Tab: Hashable { case transcript, summary }
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: DS.Space.tabGap) {
            tab("Transcript", .transcript)
            tab("Summary", .summary)
        }
        .fixedSize()
    }

    private func tab(_ title: String, _ tab: Tab) -> some View {
        let isOpen = selection == tab
        return Button { selection = tab } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Eyebrow(title, color: isOpen ? DS.Color.ink : DS.Color.dim)
                Spacer(minLength: 0)
                Rectangle()
                    .fill(isOpen ? DS.Color.ink : Color.clear)
                    .frame(height: DS.Border.bar)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}
