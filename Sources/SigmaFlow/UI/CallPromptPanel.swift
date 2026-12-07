import AppKit
import SwiftUI

/// "Record this meeting?", above the Dock where dictation shows, the moment a call app opens
/// the microphone (docs/mockups/meeting-call-detect.html, picks A A A B).
///
/// SigmaFlow's own icon, the question, two buttons (docs/mockups/call-card.html, 1H 2A 3A,
/// 19 Oct 2026). The card used to carry the call app's name on top, and "Dia" there read as
/// Dia asking to record. Nothing explains anything (Gokul, 13 Oct 2026:
/// "they are not auditing the app").
///
/// Since 5 Nov 2026 the two buttons are the answer itself, With video or Audio only, and
/// there is no Not now (docs/mockups/meeting-video.html, 33; Gokul: two choices, no third
/// button to close the card). A 2 px line along the card's foot runs down over
/// `DS.Motion.callAnswerWindow`; the pointer on the card holds it, and when it runs out the
/// card goes and nothing is recorded. The answer is remembered for ⌃⌥M and Record meeting.
/// A click anywhere else (7 Dec 2026, Paper Explorations, "Call card: ten ways it goes away",
/// 2) jumps the line to its last `DS.Motion.callHurryWindow` and dims the card; the pointer
/// back on it holds it at full strength, so a stray click can still be caught.
/// Either button turns the card into the recording's status row for a moment, then it goes.
/// The card also goes by itself when the call ends unanswered.
@MainActor
final class CallPrompter {
    static let shared = CallPrompter()

    private var panel: CallPromptPanel?
    private var model: CallPromptModel?

    private init() {}

    func start() {
        let watcher = CallWatcher.shared
        watcher.onStart = { [weak self] call in self?.callStarted(call) }
        watcher.onEnd = { [weak self] call in self?.callEnded(call) }
        watcher.start()
    }

    private func callStarted(_ call: CallWatcher.Call) {
        guard Settings.shared.askToRecordCalls, !MeetingSession.shared.isRecording else { return }
        // A call in a browser with SigmaFlow's extension: its popup may say to record this
        // site at once (Always record), or not to ask in this browser (Paper Explorations,
        // "Browser extension version 1", Popup / Settings).
        if call.browser != nil, BrowserBridge.shared.hasPeers {
            Task { @MainActor [weak self] in
                switch await BrowserRecordings.shared.answer(for: call) {
                case .record(let site):
                    guard !MeetingSession.shared.isRecording, !NotesSession.shared.isOpen,
                          CallWatcher.shared.current == call else { return }
                    MeetingSession.shared.start(for: call, video: false, site: site, live: true)
                case .quiet:
                    return
                case .ask:
                    guard CallWatcher.shared.current == call, !MeetingSession.shared.isRecording else { return }
                    self?.ask(call)
                }
            }
            return
        }
        ask(call)
    }

    private func ask(_ call: CallWatcher.Call) {
        let model = CallPromptModel()
        model.onRecord = { [weak self, weak model] video in
            Settings.shared.recordVideo = video
            MeetingSession.shared.start(for: call, video: video)
            guard MeetingSession.shared.isRecording, let model else {
                self?.close()
                return
            }
            model.stage = .recording
            self?.panel?.reanchor()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(DS.Motion.callConfirmHold))
                if self?.model === model { self?.close() }
            }
        }
        model.onDismiss = { [weak self] in self?.close() }
        close()
        self.model = model
        let panel = CallPromptPanel(model: model)
        self.panel = panel
        panel.present()
    }

    private func callEnded(_ call: CallWatcher.Call) {
        if model?.stage == .asking { close() }
        // Started from the card for this call: it ends with the call (Gokul, 3A).
        let session = MeetingSession.shared
        if session.isRecording, session.call == call { session.stop() }
    }

    private func close() {
        panel?.dismiss()
        panel = nil
        model = nil
    }
}

@MainActor
@Observable
final class CallPromptModel {
    enum Stage { case asking, recording }

    var stage: Stage = .asking
    /// With video (true) or Audio only.
    var onRecord: (Bool) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    /// The answer window already spent, not counting the run in progress; nil `runningSince`
    /// while the pointer holds the card, as the correction notice keeps its bar.
    private var spent: TimeInterval = 0
    private var runningSince: Date? = Date()

    var isHeld: Bool { runningSince == nil }

    /// A click landed somewhere else; the card is in its last seconds and dimmed.
    private(set) var isHurried = false

    /// The line to its last `callHurryWindow`, once. Already shorter, it keeps what it has.
    func hurry() {
        guard stage == .asking, !isHurried else { return }
        isHurried = true
        let now = Date()
        let elapsed = spent + (runningSince.map { now.timeIntervalSince($0) } ?? 0)
        let hurried = DS.Motion.callAnswerWindow - DS.Motion.callHurryWindow
        guard elapsed < hurried else { return }
        spent = hurried
        if runningSince != nil { runningSince = now }
    }

    func hold() {
        guard let since = runningSince else { return }
        spent += Date().timeIntervalSince(since)
        runningSince = nil
    }

    func release() {
        guard runningSince == nil else { return }
        runningSince = Date()
    }

    /// What the line draws: 1 when the card arrives, 0 when it goes.
    func remaining(at date: Date) -> Double {
        let elapsed = spent + (runningSince.map { date.timeIntervalSince($0) } ?? 0)
        return max(0, 1 - elapsed / DS.Motion.callAnswerWindow)
    }
}

/// The dictation overlay's card: same glass, edge and padding. Takes clicks, never key
/// focus, so the call app keeps the keyboard.
@MainActor
final class CallPromptPanel: NSPanel {
    private let model: CallPromptModel
    private var countdown: Task<Void, Never>?
    /// Clicks in other apps (global) and in SigmaFlow's own other windows (local).
    private var clickWatchers: [Any] = []
    private var isPointerOn = false

    init(model: CallPromptModel) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: DS.Material.hudWidth, height: DS.Material.toolbarHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = NSAppearance(named: .darkAqua)
        let hosting = HoverHostingView(rootView: CallPromptView(model: model))
        hosting.onHoverChange = { [weak self, weak model] inside in
            self?.isPointerOn = inside
            if inside { model?.hold() } else { model?.release() }
            self?.showHurried()
        }
        GlassCard.install(hosting, in: self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Above the Dock, centred, bottom edge fixed: the same spot as the dictation overlay.
    private func place() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + DS.Material.hudBottomInset))
        invalidateShadow()
    }

    /// The card changed size (asking to recording); keep its bottom edge where it was.
    func reanchor() {
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.layoutIfNeeded()
            self?.place()
        }
    }

    func present() {
        layoutIfNeeded()
        place()
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeIn
            animator().alphaValue = 1
        }
        // A tracking area only reports crossings: a pointer already there holds it now.
        if frame.contains(NSEvent.mouseLocation) {
            isPointerOn = true
            model.hold()
        }
        watchClicks()
        countdown = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.model.stage == .asking, self.model.remaining(at: Date()) <= 0 {
                    self.model.onDismiss()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Any click that isn't on this card. A global monitor sees other apps' clicks (no
    /// Accessibility needed for mouse events) but never SigmaFlow's own, so a local one
    /// covers the main window and the other panels.
    private func watchClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor in self?.clickedElsewhere() }
        }) {
            clickWatchers.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let window = event.window
            Task { @MainActor in
                guard let self, window !== self else { return }
                self.clickedElsewhere()
            }
            return event
        }) {
            clickWatchers.append(local)
        }
    }

    private func stopWatchingClicks() {
        clickWatchers.forEach(NSEvent.removeMonitor)
        clickWatchers = []
    }

    private func clickedElsewhere() {
        guard countdown != nil, model.stage == .asking else { return }
        model.hurry()
        showHurried()
    }

    /// Dimmed while hurried and the pointer is away; full strength under the pointer.
    private func showHurried() {
        guard countdown != nil else { return }
        let alpha = model.isHurried && !isPointerOn && model.stage == .asking ? DS.Material.callHurriedAlpha : 1
        guard alphaValue != alpha else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeIn
            animator().alphaValue = alpha
        }
    }

    func dismiss() {
        stopWatchingClicks()
        countdown?.cancel()
        countdown = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeOut
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in self?.orderOut(nil) }
        }
    }
}

struct CallPromptView: View {
    @Bindable var model: CallPromptModel
    @State private var session = MeetingSession.shared

    var body: some View {
        Group {
            switch model.stage {
            case .asking:
                HStack(alignment: .top, spacing: DS.Space.roomy - DS.Space.hair) {
                    AppIconTile(size: DS.Material.callPromptIcon)
                    VStack(alignment: .leading, spacing: DS.Space.snug - DS.Space.hair) {
                        // As tall as the icon, so the question sits level with its middle.
                        Text("Record this meeting?")
                            .font(DS.Font.transcript)
                            .foregroundStyle(DS.Color.ink)
                            .frame(minHeight: DS.Material.callPromptIcon)
                        HStack(spacing: DS.Space.snug) {
                            AppButton(title: "With video", kind: .secondary, icon: "video") { model.onRecord(true) }
                            AppButton(title: "Audio only", kind: .secondary, icon: "microphone") { model.onRecord(false) }
                        }
                    }
                }
            case .recording:
                // The overlay's status row: the steady dot, REC, the timer, the green dots.
                HStack(spacing: DS.Space.roomy - DS.Space.hair) {
                    HStack(spacing: DS.Space.snug) {
                        HUDGlyph(kind: .dot)
                        Eyebrow("Rec", color: DS.Color.ink)
                    }
                    .fixedSize()
                    Readout(text: MeetingNaming.clock(session.elapsed))
                    VUMeter(level: session.level, isActive: true)
                        .frame(width: VUMeter.naturalWidth, height: DS.Material.meterDotSize * 2)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, DS.Space.hudPadX)
        .padding(.vertical, DS.Space.hudPadY)
        .frame(width: DS.Material.hudWidth, alignment: .leading)
        .overlay(alignment: .bottomLeading) {
            if model.stage == .asking { answerLine }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Read from the clock every frame and still while held, like the correction notice's bar.
    private var answerLine: some View {
        TimelineView(.animation(minimumInterval: nil, paused: model.isHeld)) { context in
            GeometryReader { proxy in
                Rectangle()
                    .fill(DS.Color.dim)
                    .frame(width: proxy.size.width * model.remaining(at: context.date))
            }
            .frame(height: DS.Border.bar)
        }
    }
}
