import AppKit
import SwiftUI

/// The Updates card at the foot of Settings, Your data (Paper Explorations, "Updates: five
/// directions", 2 Settings card; Gokul, 30 Nov 2026): this version, whether it is the newest,
/// Check for updates, and what's new. With the silver badge in the sidebar it is the only
/// place SigmaFlow talks about updates. Every state says what happened, why, and what to do.
struct UpdatesCard: View {
    private var updates: Updates { .shared }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: DS.Space.base) {
                AppIconTile(size: DS.Control.updatesAppIcon)
                VStack(alignment: .leading, spacing: DS.Space.captionGap) {
                    Text("SigmaFlow \(Updates.currentVersion)")
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.ink)
                    HStack(spacing: DS.Space.fieldLabelGap) {
                        if let icon = state.icon { CarbonIcon(name: icon, size: DS.Control.iconSizeTiny) }
                        Text(state.line).font(DS.Font.caption)
                    }
                    .foregroundStyle(state.isProblem ? DS.Color.ink : DS.Color.inkSecondary)
                }
                .padding(.vertical, DS.Space.rowPadY)
                Spacer(minLength: 0)
                HStack(spacing: DS.Space.snug) {
                    if let version = state.whatsNew, let url = Updates.releasePage(version) {
                        AppButton(title: version == Updates.currentVersion ? "What's new" : "What's new in \(version)",
                                  trailingIcon: "arrow--up-right") { NSWorkspace.shared.open(url) }
                    }
                    action
                }
            }
            .padding(.horizontal, DS.Space.rowPadX)
            .frame(minHeight: DS.Material.cardRowHeight)
        } footer: {
            CardFooter(hint: state.footer) { EmptyView() }
        }
    }

    @ViewBuilder
    private var action: some View {
        if let ready = updates.readyVersion {
            if updates.restartWanted {
                Text("Relaunches when nothing is running")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.inkSecondary)
            } else {
                AppButton(title: "Relaunch to update to \(ready)", kind: .inverted, icon: "restart") {
                    updates.requestRestart()
                }
            }
        } else {
            switch updates.status {
            case .idle:
                AppButton(title: "Check for updates", kind: .secondary) { updates.checkNow() }
            case .checking:
                AppButton(title: "Check for updates", kind: .secondary, isEnabled: false) {}
            case .downloading:
                EmptyView()
            case .failed:
                AppButton(title: "Try again", kind: .secondary) { updates.checkNow() }
            case .blocked:
                AppButton(title: "Download from GitHub", kind: .inverted, trailingIcon: "arrow--up-right") {
                    if let url = Updates.latestRelease { NSWorkspace.shared.open(url) }
                }
            case .available(let version):
                AppButton(title: "Update to \(version)", kind: .inverted, icon: "download") {
                    updates.installAvailable()
                }
            }
        }
    }

    /// The words and icon for what the updater is doing now.
    private struct Words {
        var icon: String?
        var line: String
        var footer: String
        var whatsNew: String?
        var isProblem = false
    }

    private var state: Words {
        let current = Updates.currentVersion
        if let ready = updates.readyVersion {
            return Words(
                icon: "restart", line: "\(ready) is downloaded and ready",
                footer: "Relaunching takes a few seconds and brings back the page you were on. If you'd rather not now, \(ready) goes in the next time you quit.",
                whatsNew: ready)
        }
        switch updates.status {
        case .idle:
            guard let checked = updates.lastChecked else {
                return Words(icon: nil, line: "Not checked yet", footer: Self.everyDay, whatsNew: current)
            }
            return Words(icon: "checkmark--outline", line: "Up to date. Checked \(Self.phrase(checked)).",
                         footer: Self.everyDay, whatsNew: current)
        case .checking:
            return Words(icon: "in-progress", line: "Checking for a new version", footer: Self.everyDay, whatsNew: current)
        case .downloading(let version, let bytes):
            let size = bytes > 0
                ? " (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))" : ""
            return Words(icon: "download", line: "Downloading \(version)\(size)",
                         footer: "You can keep working. SigmaFlow says here and in the sidebar when it's ready.",
                         whatsNew: version)
        case .failed(let offline):
            return Words(
                icon: "warning", line: "Couldn't check for updates",
                footer: offline
                    ? "New versions come from GitHub, and SigmaFlow couldn't reach it. Check that your Mac is online, then try again. SigmaFlow also tries by itself every day."
                    : "The check didn't finish. Try again in a while. SigmaFlow also tries by itself every day.",
                whatsNew: current, isProblem: true)
        case .blocked:
            return Words(
                icon: "warning", line: "SigmaFlow can't update itself on this Mac",
                footer: "macOS stopped the part of SigmaFlow that installs updates. Download the newest version once and drag it into Applications. Updates work by themselves again from then on.",
                whatsNew: nil, isProblem: true)
        case .available(let version):
            return Words(
                icon: "download", line: "SigmaFlow \(version) is available",
                footer: "SigmaFlow couldn't put \(version) in by itself. Press Update to \(version), then Install. Your Mac may ask for your password.",
                whatsNew: version)
        }
    }

    private static let everyDay = "SigmaFlow looks for a new version every day, downloads it by itself, and puts it in the next time you quit."

    /// "today at 9.02 am", "yesterday at 6.40 pm", "on 28 Nov".
    static func phrase(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = timeFormatter.string(from: date)
        if calendar.isDateInToday(date) { return "today at \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday at \(time)" }
        return "on \(dayFormatter.string(from: date))"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h.mm a"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM"
        return f
    }()
}
