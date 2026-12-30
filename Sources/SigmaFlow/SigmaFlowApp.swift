import AppKit
import AVFoundation
import SwiftUI
import Synchronization

@main
struct SigmaFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The main window. A `Window` rather than a `WindowGroup`: this app has one front
        // panel, and letting ⌘N spawn a second copy of a tape deck makes no sense.
        Window("SigmaFlow", id: "main") {
            MainWindow(controller: delegate.controller)
        }
        // No title bar: the grey strip would be the one surface that isn't black. The
        // traffic lights float over the sidebar, which leaves room for them.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: DS.Material.windowWidth, height: DS.Material.windowHeight)
        .windowResizability(.contentMinSize)
        // The first open starts on the setup window; this one opens when it is done.
        .defaultLaunchBehavior(Settings.shared.firstOpenDone ? .automatic : .suppressed)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                WelcomeCommand(controller: delegate.controller)
                Button("Show Dictionary in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([DictionaryStore.fileURL])
                }
            }
        }

        // The first open (docs/mockups/onboarding.html): its own small window, before the app.
        Window("Welcome to SigmaFlow", id: "welcome") {
            OnboardingView(controller: delegate.controller)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(Settings.shared.firstOpenDone ? .suppressed : .presented)
        .restorationBehavior(.disabled)

        // Fully qualified: this app has its own `Settings` type, which otherwise shadows
        // SwiftUI's settings scene.
        SwiftUI.Settings {
            SettingsWindow(controller: delegate.controller)
        }

        // Secondary now: status and the hotkey while you're working in another app.
        MenuBarExtra {
            MenuContent(controller: delegate.controller)
        } label: {
            // Carbon, like every other icon. The filled recording glyph stays up for the
            // whole meeting so nobody in the room can miss that the mic is open.
            MenuBarGlyph(
                isDictating: delegate.controller.state.isActive,
                isRecordingMeeting: delegate.meetings.isRecording)
                .modifier(MainWindowOpener(delegate: delegate))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = DictationController()
    let meetings = MeetingSession.shared
    private var hud: HUDPanel?
    private let spotlight = Spotlight()
    private var stateObservation: NSObjectProtocol?
    /// Recordings opened before the SigmaFlow folder was looked for (a drop on the Dock icon
    /// that launched the app); filed once it has been.
    private var waitingRecordings: [URL] = []
    private var isLaunched = false
    /// Opens the main window when it is closed. Set by the menu bar icon, the one SwiftUI
    /// view that is always drawn, since `openWindow` only exists inside SwiftUI.
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before anything else starts: no hotkeys, no call watching, no SigmaFlow folder.
        if MeetingCheck.runIfRequested() { return }
        if SearchCheck.runIfRequested() { return }
        if WriteCheck.runIfRequested() { return }
        if SummaryCheck.runIfRequested() { return }
        if AskCheck.runIfRequested() { return }
        if BrowserCheck.runIfRequested() { return }
        if TypingCheck.runIfRequested() { return }
        if NotesCheck.runIfRequested() { return }
        if TinyASRCheck.runIfRequested() { return }
        if ReadmeFrames.runIfRequested(controller: controller) { return }

        // A regular app now: dock icon, app menu, standard windows. The HUD is still a
        // non-activating panel, so dictating into another app never steals its focus — that
        // property belongs to the panel, not to the activation policy.
        NSApp.setActivationPolicy(.regular)

        hud = HUDPanel(controller: controller)

        // The first open: Right ⌘ becomes the key and Parakeet starts arriving now, before
        // the hotkey is armed below, so the talking step usually finds it already here.
        let isFirstOpen = !Settings.shared.firstOpenDone
        if isFirstOpen { FirstOpen.shared.beginFirstRun(controller: controller) }

        // Every launch after the first opens on Transcriptions, Insights tab (19 Nov 2026,
        // Gokul), whatever was open when SigmaFlow quit. Within a run the window still
        // reopens where it was left. The first open keeps its own landing (History, 8E), and
        // a recording opened with the launch still brings Meetings forward below.
        if !isFirstOpen, !CommandLine.arguments.contains("--snapshot-dir") {
            Settings.shared.lastPage = MainWindow.Section.transcriptions.rawValue
            Settings.shared.openTabs["transcriptions"] = TranscriptionsPage.Tab.insights.rawValue
        }

        // The SigmaFlow folder: made on the first run, found again on every later one. A
        // recording left behind by a quit mid-meeting is filed now rather than lost.
        MeetingLibrary.shared.locate()
        meetings.recoverUnfiled()
        // Recordings from the Dock and Finder (docs/mockups/meeting-drop-discover.html, 16, 17).
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        isLaunched = true
        if !waitingRecordings.isEmpty { addRecordings(waitingRecordings) }
        waitingRecordings = []
        // Dictations sit in the same folder: the first time, the whole history moves in.
        RunLog.settle()
        // Search: lines and pictures not yet read, from recordings made before or while away.
        // Not in a snapshot run, which draws the pages and quits.
        if !CommandLine.arguments.contains("--snapshot-dir") { PictureReader.shared.catchUp() }
        // Watches for a call app opening the microphone, to offer to record the call.
        CallPrompter.shared.start()
        // SigmaFlow's browser extension: the socket its helper connects to, and the helper's
        // manifest in each browser (Support/BrowserBridge.swift).
        BrowserBridge.shared.start()

        if !controller.activate() {
            // The setup window asks for Accessibility itself, in its own step.
            if !isFirstOpen { Permissions.promptForAccessibility() }
            // The tap can only be created once the user grants Accessibility, and there's
            // no notification for that — poll until it takes.
            retryActivation()
        }

        // Local models take seconds to load from disk, and that cost lands on whichever
        // dictation touches them first — so the first hold after every launch would stall
        // with the HUD showing nothing. Warm the active model in the background instead,
        // but only when it's actually going to be used and is already downloaded.
        let activeModel = Settings.shared.activeModel
        if activeModel != .apple, ModelLibrary.isOnDisk(activeModel) {
            Task.detached(priority: .utility) {
                try? await SpeechModelStores.warm(activeModel)
            }
        }

        observeState()
        // Updates from GitHub releases, installed when SigmaFlow quits (Support/Updates.swift).
        Updates.shared.start(controller: controller)
        Log.app.info("SigmaFlow ready — hold \(Settings.shared.pushToTalkKey.displayName) to dictate")
        WindowSnapshots.runIfRequested(controller: controller)
    }

    /// A recording dropped on the Dock icon, or opened with SigmaFlow from Finder: filed as a
    /// meeting exactly like a drop on the page (pick 16). The Info.plist declares audio and
    /// video at the Alternate rank, so SigmaFlow is offered but never becomes their default app.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        guard isLaunched else {
            waitingRecordings += files
            return
        }
        addRecordings(files)
    }

    /// Finder's right-click Transcribe with SigmaFlow (pick 17), the `NSServices` entry in
    /// the Info.plist; `NSMessage` names this method.
    @objc func transcribeRecordings(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        application(NSApp, open: urls ?? [])
    }

    /// The Meetings page comes forward, so the new row is in view as it transcribes. Before
    /// the first open is done the setup window stays the only window, and the recording is
    /// simply filed.
    private func addRecordings(_ urls: [URL]) {
        if Settings.shared.firstOpenDone {
            Settings.shared.lastPage = MainWindow.Section.meetings.rawValue
            NSApp.activate()
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                openMainWindow?()
            }
        }
        MeetingLibrary.shared.add(recordings: urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.deactivate()
        TypedWords.shared.save()
    }

    /// Shows and hides the HUD in step with the controller's state.
    private func observeState() {
        withObservationTracking {
            _ = controller.state
            _ = controller.styleActivity
            _ = controller.isPreview
            _ = controller.writing
            _ = controller.isWriting
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // A preview run draws in the overlay tiles on Settings, never in the panel.
                let dictating = self.controller.state.isActive && !self.controller.isPreview
                // Copied (Autowrite's, or a dictation with nowhere to type) and Couldn't write
                // outlast the run itself.
                let writingNotice = self.controller.writing != nil && !self.controller.isPreview
                // So does an error: until 26 Nov 2026 the panel began fading the moment one
                // appeared, so a reason was on screen for 0.3 s and nobody could read it.
                var erring = false
                if case .error = self.controller.state { erring = !self.controller.isPreview }
                if dictating || writingNotice || erring || self.controller.styleActivity != nil {
                    self.hud?.present()
                } else {
                    self.hud?.dismiss()
                }
                // Autowrite dims all but the window it writes into while it listens and writes.
                if self.controller.isWriting { self.spotlight.show() } else { self.spotlight.hide() }
                self.observeState()
            }
        }
    }

    private func retryActivation() {
        Task { @MainActor in
            while !Permissions.hasAccessibility {
                try? await Task.sleep(for: .seconds(1))
            }
            controller.activate()
            Log.app.info("Accessibility granted — hotkey armed")
        }
    }
}

/// App menu: Welcome to SigmaFlow, the setup window again from its first step.
private struct WelcomeCommand: View {
    let controller: DictationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Welcome to SigmaFlow") {
            FirstOpen.shared.reopen(controller: controller)
            openWindow(id: "welcome")
        }
    }
}

/// Hands the app delegate a way to open the main window, from inside SwiftUI where
/// `openWindow` lives.
private struct MainWindowOpener: ViewModifier {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let open = openWindow
            delegate.openMainWindow = { open(id: "main") }
        }
    }
}

/// The menu bar icon as an NSImage: MenuBarExtra labels can't take a resizable SwiftUI
/// image, so the Carbon SVG is handed over pre-sized.
private struct MenuBarGlyph: View {
    let isDictating: Bool
    let isRecordingMeeting: Bool

    var body: some View {
        let name = isRecordingMeeting ? "recording--filled" : (isDictating ? "microphone--filled" : "microphone")
        if let image = CarbonIconCache.nsImage(named: name, size: 16) {
            Image(nsImage: image)
        } else {
            Text("Σ")
        }
    }
}

private struct MenuContent: View {
    @Bindable var controller: DictationController
    @State private var settings = Settings.shared

    /// Only models that are actually on this Mac — downloading belongs to the Models page.
    private var readyModels: [SpeechModelID] {
        SpeechModelID.allCases.filter { ModelLibrary.isOnDisk($0) }
    }

    var body: some View {
        Text("Hold \(settings.pushToTalkKey.displayName) to dictate")

        Divider()

        Picker("Model", selection: $settings.activeModel) {
            ForEach(readyModels, id: \.self) { model in
                Text(model.displayName).tag(model)
            }
        }

        // The same three choices, in the same words, as Settings' "Clean up what you say".
        Picker("Clean up what you say", selection: Binding(
            get: { settings.cleanupEnabled ? (settings.smartCleanup ? 2 : 1) : 0 },
            set: { choice in
                settings.cleanupEnabled = choice > 0
                if choice > 0 { settings.smartCleanup = choice == 2 }
            }
        )) {
            Text("Off").tag(0)
            Text("Basic fixes").tag(1)
            Text("With Apple Intelligence").tag(2)
                .selectionDisabled(!FoundationModelFormatter.isAvailable)
        }

        Toggle("Sound", isOn: $settings.soundEnabled)

        Divider()

        if !Permissions.hasAccessibility {
            Button("Allow Accessibility") { Permissions.openAccessibilitySettings() }
        }
        if !Permissions.hasMicrophone {
            Button("Allow Microphone") { Permissions.openMicrophoneSettings() }
        }

        Button("Quit SigmaFlow") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}


/// A developer aid: `SigmaFlow --snapshot-dir DIR --pages models,styles/custom,...`
/// opens each page (and tab), draws the main window to DIR/<page>[-<tab>].png, and quits.
/// `--snapshot-size WxH` draws at another window size (the minimum is 980x620).
/// `--snapshot-root DIR` reads a made-up SigmaFlow folder in place of the real one.
/// The window draws itself, so no screen-recording grant is needed; vibrancy behind the
/// sidebar is composited by the window server and does not appear in the file.
@MainActor
enum WindowSnapshots {
    static func runIfRequested(controller: DictationController) {
        let args = CommandLine.arguments
        guard let dirIndex = args.firstIndex(of: "--snapshot-dir"), dirIndex + 1 < args.count else { return }
        let directory = URL(fileURLWithPath: args[dirIndex + 1], isDirectory: true)
        var pages = MainWindow.Section.allCases.map { ($0.rawValue, nil as String?) }
        if let pagesIndex = args.firstIndex(of: "--pages"), pagesIndex + 1 < args.count {
            pages = args[pagesIndex + 1].split(separator: ",").map { spec in
                let parts = spec.split(separator: "/", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? parts[1] : nil)
            }
        }
        var size = CGSize(width: DS.Material.windowWidth, height: DS.Material.windowHeight)
        if let sizeIndex = args.firstIndex(of: "--snapshot-size"), sizeIndex + 1 < args.count {
            let parts = args[sizeIndex + 1].lowercased().split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { size = CGSize(width: parts[0], height: parts[1]) }
        }
        if let rootIndex = args.firstIndex(of: "--snapshot-root"), rootIndex + 1 < args.count {
            MeetingLibrary.shared.stageForPicture(root: URL(fileURLWithPath: args[rootIndex + 1], isDirectory: true))
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            for (page, tab) in pages {
                if page == "welcome" {
                    // `--pages welcome/talk`: the setup window at one of its steps.
                    FirstOpen.shared.showForSnapshot(FirstOpen.Step(rawValue: tab ?? "") ?? .welcome)
                    try? await Task.sleep(for: .seconds(0.3))
                    let renderer = ImageRenderer(
                        content: OnboardingView(controller: controller)
                            .environment(\.colorScheme, .dark)
                            .environment(\.isSnapshotting, true))
                    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
                    let file = directory.appendingPathComponent("welcome-\(tab ?? "welcome").png")
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let rep = NSBitmapImageRep(data: tiff),
                       let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: file)
                    }
                    continue
                }
                // `--pages question/meeting` (meetings, conversation, picture, dictations,
                // learned): the delete question over the page it is asked on, with the first
                // of each from the folder being read.
                var question: (DeleteQuestion, noun: String)?
                var page = page, tab = tab
                let asking = page == "question" ? (tab ?? "meeting") : nil
                if page == "question" {
                    guard let asked = deleteQuestion(tab ?? "meeting") else { continue }
                    question = (DeleteQuestion(subject: asked.subject), asked.noun)
                    page = asked.page
                    tab = nil
                }
                // A page named without a tab draws its first tab, not whichever one an earlier
                // run left open (`meetings` drew a transcript after `meetings/transcript`).
                Settings.shared.openTabs[page] = tab
                Settings.shared.lastPage = page
                try? await Task.sleep(for: .seconds(0.8))
                // The window only lends its scale; a launch that restores no window (the app
                // was last quit with it closed) still draws, at the screen's scale.
                let window = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 600 })
                let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
                var name = tab.map { "\(page)-\($0)" } ?? page
                if let asking { name = "question-\(asking)" }
                let file = directory.appendingPathComponent("\(name).png")
                // SwiftUI's own offscreen renderer draws the whole hierarchy at the window's
                // size, dark, at 2x. Vibrancy views draw nothing here; everything else does.
                let renderer = ImageRenderer(
                    content: MainWindow(controller: controller)
                        .overlay {
                            if let question {
                                HStack(spacing: 0) {
                                    Color.clear.frame(width: DS.Material.sidebarWidth)
                                    DeleteQuestionView(question: question.0, noun: question.noun, onCancel: {}, onDelete: {})
                                }
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .environment(\.colorScheme, .dark)
                        .environment(\.isSnapshotting, true)
                )
                renderer.scale = scale
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: file)
                }
            }
            NSApp.terminate(nil)
        }
    }

    /// What `--pages question/<kind>` asks about, and the page it is asked on.
    private static func deleteQuestion(_ kind: String) -> (subject: DeleteQuestion.Subject, noun: String, page: String)? {
        let meetings = MeetingLibrary.shared.meetings
        let conversations = MeetingLibrary.conversations.meetings
        switch kind {
        case "meetings":
            return meetings.count > 1 ? (.meetings(Array(meetings.prefix(3))), "meeting", "meetings") : nil
        case "conversation":
            return conversations.first.map { (.meetings([$0]), "conversation", "conversations") }
        case "picture":
            guard let meeting = conversations.first(where: { !$0.photos.isEmpty }),
                  let photo = meeting.photos.first else { return nil }
            return (.picture(meeting, path: "Photos/\(photo.lastPathComponent)", time: 30, isScreenshot: false),
                    "conversation", "conversations")
        case "dictations":
            let runs = Array(RunStore.shared.runs.suffix(4))
            return runs.isEmpty ? nil : (.transcriptions(runs), "dictation", "transcriptions")
        case "learned":
            let learned = DictionaryStore.shared.entries.filter { $0.learnedOn != nil }
            return learned.isEmpty ? nil : (.learned(learned), "learned word", "dictionary")
        default:
            return meetings.first.map { (.meetings([$0]), "meeting", "meetings") }
        }
    }
}


/// A developer aid: `SigmaFlow --transcribe-meeting AUDIO OUT.md [--language english|tamil]`
/// transcribes a recording exactly as Stop does, writes the .md to OUT.md, and quits. It runs
/// instead of the app, so a copy launched beside the installed one starts no hotkeys and no
/// call watching and never touches the SigmaFlow folder. Without `--language` the meeting is
/// heard by ear, as after Stop.
@MainActor
enum MeetingCheck {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        // `--title-check FOLDER`: the title that recording would be given, and how long it took.
        // Reads the .md only; nothing is renamed.
        if let index = args.firstIndex(of: "--title-check"), index + 1 < args.count {
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                guard let meeting = MeetingLibrary.read(URL(fileURLWithPath: args[index + 1])) else {
                    print("title check: no recording there")
                    return NSApp.terminate(nil)
                }
                let started = Date()
                let title = await MeetingTitler.title(for: meeting.lines.map(\.text), language: meeting.language ?? .english)
                print("title check: \(title ?? "(none)"), \((meeting.language ?? .english).label), \(Int(Date().timeIntervalSince(started))) s")
                NSApp.terminate(nil)
            }
            return true
        }
        // `--split-check FOLDER [PAIRS]`: how well Split here's second listen finds a time.
        // Joins pairs of neighbouring rows by different speakers, as the diarizer sometimes
        // does, splits each at the join as `MeetingLibrary.split` would, and prints the second
        // row's real time beside the estimate and the time heard again. Reads, writes nothing.
        if let index = args.firstIndex(of: "--split-check"), index + 1 < args.count {
            NSApp.setActivationPolicy(.accessory)
            let pairs = index + 2 < args.count ? Int(args[index + 2]) ?? 12 : 12
            Task { @MainActor in
                guard let meeting = MeetingLibrary.read(URL(fileURLWithPath: args[index + 1])), let audio = meeting.audioURL else {
                    print("split check: no recording there")
                    return NSApp.terminate(nil)
                }
                // The .md first: one row in, two out, every other line as it was, and back.
                if let url = meeting.transcriptURL, let text = try? String(contentsOf: url, encoding: .utf8),
                   let row = meeting.lines.firstIndex(where: { !$0.isScreenshot && LineSplit.words($0.text).count > 3 }) {
                    let words = LineSplit.words(meeting.lines[row].text)
                    var head = meeting.lines[row], tail = head
                    head.text = words.prefix(2).joined(separator: " ")
                    tail.text = words.dropFirst(2).joined(separator: " ")
                    tail.start += 1
                    let split = MeetingMarkdown.splittingRow(text, at: row, into: [head, tail])
                    let after = MeetingMarkdown.parse(split).lines
                    let back = MeetingMarkdown.splittingRow(MeetingMarkdown.splittingRow(split, at: row + 1, into: []), at: row, into: [meeting.lines[row]])
                    let ok = after.count == meeting.lines.count + 1 && after[row].text == head.text && after[row + 1].text == tail.text
                        && after[row + 1].start == tail.start && Array(after[(row + 2)...]) == Array(meeting.lines[(row + 1)...])
                        && back == text
                    print("split check: the .md \(ok ? "splits and joins back exactly" : "DID NOT split cleanly")")
                }
                let lines = meeting.lines.filter { !$0.isScreenshot }
                let joins = lines.indices.dropLast(2).filter { lines[$0].speaker != lines[$0 + 1].speaker }
                let step = max(1, joins.count / max(1, pairs))
                var estimateOff: [Double] = [], heardOff: [Double] = []
                for at in stride(from: 0, to: joins.count, by: step).map({ joins[$0] }).prefix(pairs) {
                    let a = lines[at], b = lines[at + 1], next = lines[at + 2].start
                    let estimate = LineSplit.estimate(start: a.start, next: next, first: a.text, second: b.text)
                    let started = Date()
                    let heard = await Task.detached {
                        await LineSplit.heardStart(audio: audio, start: a.start, next: next, first: a.text, second: b.text)
                    }.value
                    estimateOff.append(abs(estimate - b.start))
                    if let heard { heardOff.append(abs(heard.rounded(.down) - b.start)) }
                    print(String(
                        format: "[%@] real %4.0f  estimate %6.1f  heard %@  (%.1f s)  %@",
                        MeetingNaming.clock(a.start), b.start, estimate,
                        heard.map { String(format: "%6.1f", $0) } ?? "  none", Date().timeIntervalSince(started),
                        String(b.text.prefix(40))))
                }
                func median(_ values: [Double]) -> Double { values.isEmpty ? .nan : values.sorted()[values.count / 2] }
                print(String(
                    format: "split check: %d joins, estimate off by %.1f s (median), heard off by %.1f s in %d of them",
                    estimateOff.count, median(estimateOff), median(heardOff), heardOff.count))
                NSApp.terminate(nil)
            }
            return true
        }
        if let index = args.firstIndex(of: "--mic-check"), index + 2 < args.count {
            NSApp.setActivationPolicy(.accessory)
            micCheck(seconds: Double(args[index + 1]) ?? 3, folder: URL(fileURLWithPath: args[index + 2]))
            return true
        }
        if let index = args.firstIndex(of: "--video-check"), index + 2 < args.count {
            NSApp.setActivationPolicy(.accessory)
            videoCheck(seconds: Double(args[index + 1]) ?? 30, folder: URL(fileURLWithPath: args[index + 2]))
            return true
        }
        guard let index = args.firstIndex(of: "--transcribe-meeting"), index + 2 < args.count else { return false }
        NSApp.setActivationPolicy(.accessory)
        let audio = URL(fileURLWithPath: args[index + 1])
        let out = URL(fileURLWithPath: args[index + 2])
        var language: MeetingLanguage?
        if let flag = args.firstIndex(of: "--language"), flag + 1 < args.count {
            language = MeetingLanguage(rawValue: args[flag + 1])
        }
        Task { @MainActor in
            let started = Date()
            do {
                let transcript = try await MeetingProcessor.transcribe(audio: audio, language: language) { _ in }
                let markdown = MeetingMarkdown.render(
                    name: audio.deletingPathExtension().lastPathComponent, date: started,
                    duration: MeetingLibrary.audioSeconds(audio), lines: transcript.lines,
                    audioFileName: audio.lastPathComponent, language: transcript.language, speakers: transcript.speakers)
                try markdown.write(to: out, atomically: true, encoding: .utf8)
                print("meeting check: \(transcript.lines.count) rows, \(transcript.language.label), \(Int(Date().timeIntervalSince(started))) s")
            } catch {
                print("meeting check failed: \(error.localizedDescription)")
            }
            NSApp.terminate(nil)
        }
        return true
    }

    /// `--mic-check SECONDS FOLDER`: records from the microphone the way the app does, with the
    /// Microphone setting as saved: three dictation captures with a pause between (presses),
    /// then a meeting recording to FOLDER/meeting.m4a, and writes what each heard to
    /// FOLDER/report.txt. Start it with `open -n -a` so the app's microphone grant applies.
    /// Read coreaudiod's `reqDeviceType` lines around it to see whether AirPods left A2DP.
    private static func micCheck(seconds: Double, folder: URL) {
        Task { @MainActor in
            var report: [String] = []
            func say(_ line: String) {
                print("mic check: \(line)")
                report.append(line)
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                try? report.joined(separator: "\n").write(
                    to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            let chosen = Settings.shared.microphoneID
            say("Microphone setting: \(chosen ?? "Automatic"), opens \(MicrophoneDevices.describeCapture(chosen: chosen))")
            let capture = AudioCapture()
            let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
            for press in 1...3 {
                let frames = Mutex(0)
                do {
                    try capture.start(
                        outputFormat: format, inputDeviceUID: chosen,
                        onBuffer: { chunk in frames.withLock { $0 += Int(chunk.buffer.frameLength) } },
                        onLevel: { _ in })
                } catch {
                    return say("dictation \(press) didn't start: \(error.localizedDescription)")
                }
                try? await Task.sleep(for: .seconds(seconds))
                capture.stop()
                say("dictation \(press): \(capture.report.logLine), \(frames.withLock { $0 }) frames at 16 kHz handed on")
                try? await Task.sleep(for: .seconds(2))
            }
            let recorder = MeetingRecorder()
            let file = folder.appendingPathComponent("meeting.m4a")
            do {
                try recorder.start(to: file, inputDeviceUID: chosen, onLevel: { _ in })
            } catch {
                return say("meeting didn't start: \(error.localizedDescription)")
            }
            try? await Task.sleep(for: .seconds(seconds))
            let result = recorder.stop()
            say(String(format: "meeting: %.1f s written to %@", result?.seconds ?? 0, file.lastPathComponent))
        }
    }

    /// `--video-check SECONDS FOLDER`: films the screen under the pointer as a meeting with
    /// video does, then makes the .mp4 with silence for its sound, and writes what it cost to
    /// FOLDER/report.txt: SigmaFlow's own CPU, the film's size, the stills kept. The encoding
    /// itself runs on the media engine, outside this process. Screen Recording must be allowed
    /// for this copy, so start it with `open`, not from a shell.
    private static func videoCheck(seconds: Double, folder: URL) {
        Task { @MainActor in
            var report: [String] = []
            func say(_ line: String) {
                print("video check: \(line)")
                report.append(line)
            }
            func cpu() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                    + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            }
            let fm = FileManager.default
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                try? report.joined(separator: "\n").write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            guard MeetingVideo.isAllowed else { return say("Screen Recording is not allowed for this copy") }
            let film = folder.appendingPathComponent("film.mov")
            let stills = folder.appendingPathComponent("stills")
            let video = MeetingVideo()
            let before = cpu()
            do {
                try await video.start(to: film, stills: stills, startedAt: CMClockGetTime(CMClockGetHostTimeClock()), call: nil)
            } catch {
                return say("couldn't start: \(error.localizedDescription)")
            }
            try? await Task.sleep(for: .seconds(seconds))
            let filmed = await video.stop()
            let used = cpu() - before
            let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Double($0) / 1_000_000 } ?? 0 }
            let kept = (try? fm.contentsOfDirectory(atPath: stills.path))?.count ?? 0
            say("filmed \(filmed) for \(Int(seconds)) s, SigmaFlow's CPU \(String(format: "%.1f", used / seconds * 100))% of one core")
            say("film \(String(format: "%.1f", size(film))) MB, about \(String(format: "%.2f", size(film) / seconds * 3.6)) GB an hour, \(kept) stills")
            guard filmed else { return }

            let sound = folder.appendingPathComponent("sound.m4a")
            do {
                let out = try AVAudioFile(
                    forWriting: sound,
                    settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MeetingRecorder.sampleRate, AVNumberOfChannelsKey: 1],
                    commonFormat: .pcmFormatFloat32, interleaved: false)
                let chunk = AVAudioFrameCount(MeetingRecorder.sampleRate)
                if let silence = AVAudioPCMBuffer(pcmFormat: MeetingRecorder.outputFormat, frameCapacity: chunk) {
                    silence.frameLength = chunk
                    for _ in 0..<Int(seconds) { try out.write(from: silence) }
                }
            } catch {
                return say("couldn't write the silence: \(error.localizedDescription)")
            }
            let movie = folder.appendingPathComponent("movie.mp4")
            let started = Date()
            do {
                try await MeetingMovie.make(film: film, sound: sound, into: movie)
                say("movie in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(String(format: "%.1f", size(movie))) MB")
            } catch {
                say("couldn't make the movie: \(error.localizedDescription)")
            }
        }
    }
}
