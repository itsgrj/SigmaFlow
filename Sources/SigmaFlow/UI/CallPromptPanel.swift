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
/// 2) drains the line from where it stands to empty over `DS.Motion.callHurryWindow`, and
/// the card fades out over those seconds in step with it (8 Dec 2026, Gokul: it dimmed at
/// once and only faded at the end, and the line jumped); the pointer back on it brings it back to full strength and holds it, so a
/// stray click can still be caught.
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

    /// The pointer is on the card: the close icon shows.
    var isPointerOn = false

    /// Straight to the last `callHurryWindow`, once. Already there, it keeps what it has.
    func hurry() {
        guard stage == .asking else { return }
        let now = Date()
        let hurried = DS.Motion.callAnswerWindow - DS.Motion.callHurryWindow
        guard elapsed(at: now) < hurried else { return }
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

    func secondsLeft(at date: Date) -> TimeInterval {
        max(0, DS.Motion.callAnswerWindow - elapsed(at: date))
    }

    private func elapsed(at date: Date) -> TimeInterval {
        spent + (runningSince.map { date.timeIntervalSince($0) } ?? 0)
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
    /// Running its last fade, from full strength to nothing.
    private var isFading = false
    /// The close chip, half outside the top right corner: a window of its own riding on this
    /// one, since the card's glass is the whole of this window and nothing draws past it.
    private lazy var closeChip = CallCloseChip { [weak self] in self?.model.onDismiss() }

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
        acceptsMouseMovedEvents = true
        BackgroundCursor.allow()
        let hosting = HoverHostingView(rootView: CallPromptView(model: model))
        hosting.onHoverChange = { [weak self] _ in self?.pointerMoved() }
        GlassCard.install(hosting, in: self)
        closeChip.onHoverChange = { [weak self] _ in self?.pointerMoved() }
    }

    /// The card and the chip are two windows, so crossing from one to the other is an exit and
    /// an entry. Read where the pointer is once both have reported, not from either event.
    private func pointerMoved() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            let on = self.model.stage == .asking
                && (self.frame.contains(mouse) || (self.closeChip.isShown && self.closeChip.frame.contains(mouse)))
            self.setPointer(on: on)
        }
    }

    private func setPointer(on: Bool) {
        guard countdown != nil else { return }
        if on != model.isPointerOn {
            model.isPointerOn = on
            if on { model.hold() } else { model.release() }
        }
        closeChip.show(on && model.stage == .asking)
        updateFade()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Above the Dock, centred, bottom edge fixed: the same spot as the dictation overlay.
    private func place() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + DS.Material.hudBottomInset))
        invalidateShadow()
        closeChip.pin(to: frame)
    }

    /// The card changed size (asking to recording); keep its bottom edge where it was.
    func reanchor() {
        closeChip.show(false)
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
        addChildWindow(closeChip, ordered: .above)
        closeChip.pin(to: frame)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeIn
            animator().alphaValue = 1
        }
        watchClicks()
        countdown = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.model.stage == .asking, self.model.secondsLeft(at: Date()) <= 0 {
                    self.model.onDismiss()
                    return
                }
                self.updateFade()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        // A tracking area only reports crossings: a pointer already there holds it now.
        pointerMoved()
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
                guard let self, window !== self, window !== self.closeChip else { return }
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
        updateFade()
    }

    /// In its last `callHurryWindow` with the pointer away, the card fades to nothing over
    /// the seconds left, at an even pace, gone as the wait ends. Under the pointer it comes
    /// back to full strength quickly and holds.
    private func updateFade() {
        guard countdown != nil else { return }
        let now = Date()
        let shouldFade = model.stage == .asking && !model.isPointerOn
            && model.secondsLeft(at: now) <= DS.Motion.callHurryWindow
        guard shouldFade != isFading else { return }
        isFading = shouldFade
        NSAnimationContext.runAnimationGroup { context in
            if shouldFade {
                context.duration = model.secondsLeft(at: now)
                context.timingFunction = CAMediaTimingFunction(name: .linear)
            } else {
                context.duration = DS.Motion.fadeIn
            }
            animator().alphaValue = shouldFade ? 0 : 1
        }
    }

    func dismiss() {
        stopWatchingClicks()
        countdown?.cancel()
        countdown = nil
        closeChip.show(false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeOut
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.removeChildWindow(self.closeChip)
                self.closeChip.orderOut(nil)
                self.orderOut(nil)
            }
        }
    }
}

/// The quiet close chip: the card's own glass in a circle, a hairline edge, a grey cross, no
/// shadow. Its centre sits on the card's top right corner. Shown only while the pointer is on
/// the card; hidden, it lets every click through.
@MainActor
final class CallCloseChip: NSPanel {
    var onHoverChange: ((Bool) -> Void)?
    private(set) var isShown = false

    init(onClose: @escaping () -> Void) {
        let size = DS.Material.callCloseSize
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        appearance = NSAppearance(named: .darkAqua)
        acceptsMouseMovedEvents = true
        alphaValue = 0
        ignoresMouseEvents = true
        let hosting = HoverHostingView(rootView: CallCloseChipView(onClose: onClose))
        hosting.onHoverChange = { [weak self] inside in self?.onHoverChange?(inside) }
        GlassCard.install(hosting, in: self, radius: size / 2)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Centred on the card's top right corner.
    func pin(to card: NSRect) {
        let half = DS.Material.callCloseSize / 2
        setFrameOrigin(NSPoint(x: card.maxX - half, y: card.maxY - half))
    }

    func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        ignoresMouseEvents = !shown
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.fadeIn
            animator().alphaValue = shown ? 1 : 0
        }
    }
}

struct CallCloseChipView: View {
    let onClose: () -> Void

    var body: some View {
        Button(action: onClose) {
            CarbonIcon(name: "close", size: DS.Control.iconSizeTiny)
                .foregroundStyle(DS.Color.inkSecondary)
                .frame(width: DS.Material.callCloseSize, height: DS.Material.callCloseSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(PointerArea(cursor: .pointingHand))
        .environment(\.colorScheme, .dark)
    }
}

/// One of the card's two answers (1C): a size up from the app's buttons, sharing the row so
/// both reach the card's right edge, a shade brighter, so they draw the eye and the close
/// doesn't. SwiftUI's hover never fires while SigmaFlow is behind the call, so the hand comes
/// from `PointerArea`.
struct CallAnswerButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Control.iconGap) {
                CarbonIcon(name: icon, size: DS.Control.iconSize)
                Text(title).font(DS.Font.body)
            }
            .foregroundStyle(DS.Color.ink)
            .frame(maxWidth: .infinity)
            .frame(height: DS.Control.heightProminent)
            .background(DS.Color.selectedFill, in: RoundedRectangle(cornerRadius: DS.Radius.control))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .strokeBorder(DS.Color.borderStrong, lineWidth: DS.Border.hairline))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control))
        }
        .buttonStyle(.plain)
        .background(PointerArea(cursor: .pointingHand))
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
                            CallAnswerButton(title: "With video", icon: "video") { model.onRecord(true) }
                            CallAnswerButton(title: "Audio only", icon: "microphone") { model.onRecord(false) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        .environment(\.colorScheme, .dark)
    }
}
