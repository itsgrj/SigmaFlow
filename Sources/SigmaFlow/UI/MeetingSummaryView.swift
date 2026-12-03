import SwiftUI

/// The Summary tab's page (Paper Explorations, "Meeting transcript", 4B; beside a filmed
/// meeting's video, 4A): the sentence or two, then Decided, To do and Worth knowing, each point
/// with the time it came from, which plays from there. While it writes it shows what has come;
/// when it fails it says why and offers Try again.
struct MeetingSummaryBody: View {
    let summary: MeetingSummary?
    let isWriting: Bool
    let failure: String?
    /// Beside a video: the lines column, so no time column to line up with.
    var isNarrow = false
    let onPlay: (Double) -> Void
    let onTryAgain: () -> Void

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
                paragraph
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

    private func pointRow(_ point: MeetingSummary.Point) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.base) {
            Text(point.text)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let time = point.time {
                Button { onPlay(time) } label: {
                    Text("[\(MeetingNaming.clock(time))]")
                        .font(DS.Font.mono)
                        .foregroundStyle(DS.Color.dim)
                        .underline(pattern: .dot)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .handCursor()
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
