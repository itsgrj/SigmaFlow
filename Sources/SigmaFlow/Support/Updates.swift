import AppKit
import Sparkle

/// SigmaFlow updates itself from GitHub releases (docs/mockups/app-updates.html, picks 10 + 02,
/// 12 Nov 2026). Sparkle reads `appcast.xml` from the repo once a day (`SUFeedURL`,
/// `SUScheduledCheckInterval` in the Info.plist), downloads a newer release's DMG in the
/// background, and checks it was signed with SigmaFlow's own key (`SUPublicEDKey`; the
/// private half lives only in Gokul's login keychain, account `sigmaflow`).
///
/// **Nothing is ever asked.** The downloaded version is put in place the next time
/// SigmaFlow quits or the Mac restarts, which Sparkle does by itself at termination. Until
/// then the sidebar's version line says it is ready, with Restart (`requestRestart`). If it
/// has waited `restartAfter` and SigmaFlow is idle (nothing recording, nothing transcribing,
/// no key or mouse for `idleBeforeRestart`), SigmaFlow restarts itself. Sparkle's own windows
/// never show: taking the install over in `willInstallUpdateOnQuit` stops its scheduler, and
/// with it every reminder it would draw.
///
/// There are two places to see any of this, and only two (Gokul, 30 Nov 2026): the Updates
/// card at the foot of Settings, Your data (`UpdatesCard`, with Check for updates), and the
/// silver badge in the sidebar while a version waits. No notice after an update, no menu item.
@MainActor
@Observable
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()

    /// What the updater is doing, for the Settings card. A waiting version is `readyVersion`.
    enum Status: Equatable {
        case idle
        case checking
        /// A newer version was found and is downloading; its size when the feed gives one.
        case downloading(version: String, bytes: UInt64)
        /// The last check didn't get through. `offline`: the feed couldn't be reached at all.
        case failed(offline: Bool)
        /// macOS refused to load Sparkle, so this copy can never update itself.
        case blocked
        /// A newer version exists that Sparkle couldn't put in quietly (it wanted a password,
        /// or the update was marked critical), so it showed its own window, and that window
        /// was closed or its Skip This Version pressed. `installAvailable` opens it again.
        case available(version: String)
    }

    private(set) var status: Status = .idle
    /// When a check last got an answer, kept across launches.
    private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: Updates.lastCheckedKey) as? Date
    /// The version downloaded, checked and waiting to be put in place, as people read it.
    private(set) var readyVersion: String?
    /// Restart was pressed while something was still running; it happens once that ends.
    private(set) var restartWanted = false

    private static let lastCheckedKey = "updatesLastChecked"
    /// Where Sparkle remembers Skip This Version. A background check never finds a skipped
    /// version, so Check for updates would say "Up to date" for good (2 Dec 2026, Gokul: a
    /// version turned down by mistake had no way back). SigmaFlow has no skipping: these
    /// are cleared at every launch and before every check.
    private static let skippedKeys = ["SUSkippedVersion", "SUSkippedMajorVersion", "SUSkippedMajorSubreleaseVersion"]

    /// The running version, as people read it.
    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// A release's own page on GitHub, whose notes are its What's new.
    static func releasePage(_ version: String) -> URL? {
        URL(string: "https://github.com/itsgrj/SigmaFlow/releases/tag/v\(version)")
    }

    /// Where the newest release always is, for a copy that can't update itself.
    static let latestRelease = URL(string: "https://github.com/itsgrj/SigmaFlow/releases/latest")

    @ObservationIgnored private var updater: SPUStandardUpdaterController?
    @ObservationIgnored private weak var controller: DictationController?
    @ObservationIgnored private var installNow: (() -> Void)?
    @ObservationIgnored private var readySince: Date?
    @ObservationIgnored private var watch: Task<Void, Never>?

    /// How long a waiting update holds out for a quit before SigmaFlow restarts itself.
    private static let restartAfter: TimeInterval = 3 * 24 * 60 * 60
    /// How long the Mac must have had no key or mouse before that restart.
    private static let idleBeforeRestart: TimeInterval = 10 * 60
    /// How often a waiting update looks for its moment.
    private static let lookEvery: Duration = .seconds(30)

    /// Starts the daily check. Only in a bundle that carries a feed: a bare `swift build`
    /// binary, or a snapshot run that draws pages and quits, never looks for updates.
    func start(controller: DictationController) {
        // `--show-update STATE`: the card and the badge in one state, to look at them (with
        // `--snapshot-dir` too) without a release: checking, checked, downloading:1.3.4,
        // ready:1.3.4, available:1.3.4, offline, failed or blocked. Nothing is checked or downloaded, and
        // Restart does nothing, since there is nothing to install.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--show-update"), i + 1 < args.count {
            pretend(args[i + 1])
            return
        }
        guard updater == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              !CommandLine.arguments.contains("--snapshot-dir")
        else { return }
        // Sparkle is weak-linked: if macOS refused to load it, its classes are simply absent.
        guard NSClassFromString("SPUStandardUpdaterController") != nil else {
            Log.app.error("Sparkle did not load; SigmaFlow will not update itself")
            status = .blocked
            return
        }
        self.controller = controller
        Self.forgetSkipped()
        updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    // MARK: - Sparkle

    /// The new version is downloaded and checked. Taking the install over means Sparkle
    /// shows nothing and schedules nothing more; it still installs it when SigmaFlow quits.
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        Log.app.info("Update \(item.displayVersionString, privacy: .public) is ready; it installs when SigmaFlow quits")
        readyVersion = item.displayVersionString
        status = .idle
        installNow = immediateInstallHandler
        if readySince == nil { readySince = Date() }
        lookForTheMoment()
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        // No update is not a failure worth a word; anything else is logged, and the
        // Settings card says it (`didFinishUpdateCycleFor`).
        let code = (error as NSError).code
        guard code != Int(SUError.noUpdateError.rawValue) else { return }
        Log.app.error("Update check stopped: \(error.localizedDescription, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        status = .downloading(version: item.displayVersionString, bytes: item.contentLength)
        markChecked()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        status = .idle
        markChecked()
    }

    /// Sparkle's own window was answered. Install relaunches into the new version by itself;
    /// anything else leaves the version waiting on the Settings card and in the sidebar.
    func updater(
        _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard choice != .install, readyVersion == nil else { return }
        if choice == .skip { Self.forgetSkipped() }
        status = .available(version: updateItem.displayVersionString)
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        Log.app.error("Update download failed: \(error.localizedDescription, privacy: .public)")
        status = .failed(offline: Self.isOffline(error))
    }

    /// Every check ends here, the daily one and Check for updates alike.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        // No update, a closed install window, or an install that wants a password later are
        // not failures; Sparkle doesn't count them either.
        let quiet = [SUError.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError]
            .map { Int($0.rawValue) }
        if let error, !quiet.contains((error as NSError).code) {
            status = .failed(offline: Self.isOffline(error))
            return
        }
        switch status {
        case .checking:
            status = .idle
        case .downloading(let version, _):
            // Found, and the cycle ended without it being put in place quietly: it is still
            // waiting for the person, not still downloading.
            status = readyVersion != nil ? .idle : .available(version: version)
        default:
            break
        }
    }

    // MARK: - Check for updates

    /// Settings' Check for updates: the same quiet check as the daily one, now. A newer
    /// version downloads by itself and the badge appears; nothing else asks anything.
    func checkNow() {
        guard let updater, readyVersion == nil else { return }
        switch status {
        case .checking, .downloading, .blocked: return
        case .available: installAvailable(); return
        case .idle, .failed: break
        }
        Self.forgetSkipped()
        status = .checking
        updater.updater.checkForUpdatesInBackground()
    }

    /// Update to …: the one place SigmaFlow lets Sparkle's own window show, because the
    /// version could not go in quietly. It offers Install, and macOS asks for a password if
    /// the app's folder needs one; Install relaunches into the new version.
    func installAvailable() {
        guard let updater else { return }
        Self.forgetSkipped()
        updater.updater.checkForUpdates()
    }

    private static func forgetSkipped() {
        for key in skippedKeys { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func markChecked() {
        let now = Date()
        lastChecked = now
        UserDefaults.standard.set(now, forKey: Self.lastCheckedKey)
    }

    /// Couldn't reach GitHub at all, as opposed to something else going wrong.
    private static func isOffline(_ error: any Error) -> Bool {
        var current: NSError? = error as NSError
        while let e = current {
            if e.domain == NSURLErrorDomain { return true }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// `--show-update STATE` (see `start`).
    private func pretend(_ state: String) {
        let parts = state.split(separator: ":", maxSplits: 1).map(String.init)
        let version = parts.count > 1 ? parts[1] : "1.3.4"
        switch parts[0] {
        case "checking": status = .checking
        case "checked": lastChecked = Date()
        case "downloading": status = .downloading(version: version, bytes: 42_000_000)
        case "ready": readyVersion = version
        case "offline": status = .failed(offline: true)
        case "failed": status = .failed(offline: false)
        case "blocked": status = .blocked
        case "available": status = .available(version: version)
        default: break
        }
        if lastChecked == nil, parts[0] != "blocked" { lastChecked = Date() }
    }

    // MARK: - Restarting

    /// The sidebar's Restart. Waits for a dictation, a recording, notes or a transcript to
    /// finish, then restarts into the new version.
    func requestRestart() {
        guard installNow != nil else { return }
        restartWanted = true
        if !isBusy { install() } else { lookForTheMoment() }
    }

    private func lookForTheMoment() {
        guard watch == nil else { return }
        watch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.lookEvery)
                guard let self else { return }
                if self.isMoment { self.install(); return }
            }
        }
    }

    private var isMoment: Bool {
        guard installNow != nil, !isBusy else { return false }
        if restartWanted { return true }
        guard let readySince, Date().timeIntervalSince(readySince) >= Self.restartAfter else { return false }
        return Self.idleSeconds >= Self.idleBeforeRestart
    }

    private func install() {
        watch?.cancel()
        watch = nil
        Log.app.info("Restarting into \(self.readyVersion ?? "the new version", privacy: .public)")
        installNow?()
    }

    /// Anything a restart would cut short. Search's background reading is not on the list:
    /// it picks up where it left off after the launch.
    var isBusy: Bool {
        if let controller, controller.state != .idle || controller.writing != nil { return true }
        if MeetingSession.shared.isRecording || NotesSession.shared.isOpen { return true }
        for library in [MeetingLibrary.shared, MeetingLibrary.conversations]
        where !library.progress.isEmpty || !library.adding.isEmpty {
            return true
        }
        return false
    }

    /// Seconds since the last key press, click or mouse move anywhere on the Mac.
    private static var idleSeconds: TimeInterval {
        // kCGAnyInputEventType: every kind of input at once.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
