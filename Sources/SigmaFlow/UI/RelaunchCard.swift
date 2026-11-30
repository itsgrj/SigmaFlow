import SwiftUI

/// The foot of the sidebar while a downloaded version waits (Gokul, 30 Nov 2026; Paper
/// Explorations, "Silver badge / Ready / Claude and Grok", K): one card, all of it a button.
/// SigmaFlow's icon, "Relaunch to update", the waiting version in the silver badge under it,
/// and an arrow. Pressed while a dictation, recording, notes or a transcript still runs, it
/// says so and relaunches once that is done (`Updates.requestRestart`).
struct RelaunchCard: View {
    let version: String

    @State private var isHovering = false
    private var updates: Updates { .shared }

    var body: some View {
        Button { updates.requestRestart() } label: {
            // Top-aligned (Gokul): the icon, the words and the relaunch mark start on one line,
            // the badge under the words. The mark is Carbon `restart`, not an arrow: the card
            // relaunches, it doesn't go anywhere.
            HStack(alignment: .top, spacing: DS.Space.snug) {
                AppIconTile(size: DS.Material.logoSize)
                VStack(alignment: .leading, spacing: DS.Space.fieldLabelGap) {
                    HStack(spacing: DS.Space.tight) {
                        Text(updates.restartWanted ? "Relaunching soon" : "Relaunch to update")
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                        if !updates.restartWanted {
                            CarbonIcon(name: "restart", size: DS.Control.iconSizeTiny)
                                .foregroundStyle(isHovering ? DS.Color.ink : DS.Color.inkSecondary)
                        }
                    }
                    SilverBadge(text: version)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(DS.Space.navInset)
            .background(isHovering && !updates.restartWanted ? DS.Color.hoverFill : DS.Color.glass,
                        in: RoundedRectangle(cornerRadius: DS.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card)
                .strokeBorder(isHovering ? DS.Color.borderStrong : DS.Color.border, lineWidth: DS.Border.hairline))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card))
        }
        .buttonStyle(.plain)
        .disabled(updates.restartWanted)
        .onHover { isHovering = $0 }
        .handCursor()
        .help(updates.restartWanted
              ? "SigmaFlow relaunches into \(version) as soon as nothing is running."
              : "SigmaFlow relaunches into \(version). It takes a few seconds and brings back the page you were on.")
    }
}
