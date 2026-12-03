import AppKit
import AVFoundation
import AVKit
import SwiftUI

/// The meeting player's one row, after the player on linear.app (Gokul's screenshot of the
/// Ramp story, 3 Dec 2026; Paper Explorations, "Meeting player: where Play goes, and the video
/// controls"): white glyphs with nothing behind them. Pause or Play, the sound, the time played,
/// a thin track, the time left, the speed, and on a video picture in picture and full screen.
/// With the pointer on the track a line marks the place and the time there shows above it; a
/// click or a drag along the track plays from there.
///
/// A meeting without video carries it as its transcript bar (pick A); a filmed one on its
/// picture. Play left the header that day: it sat away from what it played.
struct PlayerControls: View {
    /// What Play plays; nil when the recording can't be played.
    let url: URL?
    let duration: TimeInterval
    /// On a video: picture in picture and full screen, and a shadow under the glyphs so a
    /// bright picture doesn't swallow them.
    var onPicture = false

    @State private var player = MeetingPlayer.shared
    /// The pointer's place along the track, 0 to 1.
    @State private var hover: Double?
    @State private var dragged: Double?

    private var isLoaded: Bool { url != nil && player.playing == url }
    private var isPlaying: Bool { isLoaded && !player.isPaused }
    private var time: Double { dragged.map { $0 * duration } ?? (isLoaded ? player.elapsed : 0) }

    var body: some View {
        HStack(spacing: DS.Material.playerGap) {
            glyph(isPlaying ? "pause--filled" : "play--filled--alt", action: toggle)
            glyph(player.isMuted ? "volume--mute--filled" : "volume--up--filled") { player.toggleMute() }
            clock(MeetingNaming.clock(time))
            track
            clock("-" + MeetingNaming.clock(max(0, duration - time)))
            Button { player.nextRate() } label: { clock(rateLabel) }
                .buttonStyle(.plain)
                .handCursor()
            if onPicture {
                glyph("popup") { VideoScreens.shared.togglePictureInPicture() }
                glyph("maximize") { if let video = player.video { VideoScreens.shared.fullScreen(video) } }
            }
        }
        .foregroundStyle(DS.Color.ink)
        .shadow(color: onPicture ? DS.Material.playerShadow : .clear, radius: DS.Material.playerShadowRadius)
        .opacity(url == nil ? DS.Material.searchFadeOpacity : 1)
        .disabled(url == nil)
    }

    private func glyph(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CarbonIcon(name: name, size: DS.Material.playerGlyph)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }

    private func clock(_ text: String) -> some View {
        Text(text)
            .font(DS.Font.monoSmall)
            .monospacedDigit()
            .fixedSize()
    }

    private var rateLabel: String {
        let rate = player.rate
        return rate == rate.rounded() ? "\(Int(rate))×" : "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    /// The played part, the rest, and where the pointer is with the time there above it.
    private var track: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.gaugeOff).frame(height: DS.Material.playerTrack)
                Capsule().fill(DS.Color.ink).frame(width: width * fraction, height: DS.Material.playerTrack)
                if let hover {
                    Rectangle()
                        .fill(DS.Color.inkSecondary)
                        .frame(width: DS.Material.playerMarker.width, height: DS.Material.playerMarker.height)
                        .offset(x: width * hover)
                    (Text(MeetingNaming.clock(hover * duration)).foregroundStyle(DS.Color.ink)
                        + Text(" / \(MeetingNaming.clock(duration))").foregroundStyle(DS.Color.inkSecondary))
                        .font(DS.Font.monoSmall)
                        .monospacedDigit()
                        .fixedSize()
                        .alignmentGuide(.leading) { $0.width / 2 - width * hover }
                        .offset(y: -DS.Material.playerMarker.height)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = min(1, max(0, point.x / width))
                case .ended: hover = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragged = min(1, max(0, $0.location.x / width)) }
                .onEnded { _ in
                    if let dragged, let url { player.play(url, from: dragged * duration) }
                    dragged = nil
                })
            .handCursor()
        }
        .frame(height: DS.Material.playerMarker.height)
    }

    private func toggle() {
        guard let url else { return }
        if isPlaying { player.pause() } else { player.play(url) }
    }
}

/// Picture in picture and full screen for the filmed meeting playing.
///
/// Both show the one `AVPlayer` the transcript plays, so the picture, the sound and the filled
/// line keep one clock: a second layer on the same player, never a second player.
@MainActor
final class VideoScreens: NSObject, NSWindowDelegate {
    static let shared = VideoScreens()

    /// The transcript's own picture, which picture in picture lifts out.
    private weak var layer: AVPlayerLayer?
    private var pictureInPicture: AVPictureInPictureController?
    private var window: NSWindow?

    /// Called by the transcript's picture once it has a layer.
    func show(_ layer: AVPlayerLayer) {
        guard layer !== self.layer else { return }
        self.layer = layer
        pictureInPicture = AVPictureInPictureController(playerLayer: layer)
    }

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        if pictureInPicture.isPictureInPictureActive {
            pictureInPicture.stopPictureInPicture()
        } else if pictureInPicture.isPictureInPicturePossible {
            pictureInPicture.startPictureInPicture()
        }
    }

    /// The picture on a screen of its own; Esc or the green button brings it back.
    func fullScreen(_ player: AVPlayer) {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let window = FullScreenWindow(
            contentRect: screen?.frame ?? .zero,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        window.contentView = view
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    nonisolated func windowDidExitFullScreen(_ notification: Notification) {
        MainActor.assumeIsolated {
            window?.close()
            window = nil
        }
    }

    /// Esc leaves full screen; a click plays or pauses.
    private final class FullScreenWindow: NSWindow {
        override func cancelOperation(_ sender: Any?) { toggleFullScreen(nil) }

        override func mouseUp(with event: NSEvent) {
            let player = MeetingPlayer.shared
            guard let url = player.playing else { return }
            if player.isPaused { player.play(url) } else { player.pause() }
        }
    }
}

/// The pointer over a filmed meeting's picture: a plus in a faint ring (Gokul, 3 Dec 2026).
/// A click anywhere on the picture plays or pauses.
@MainActor
enum PlayerCursor {
    static let plus: NSCursor = {
        let side = DS.Material.playerCursor
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: DS.Border.hairline, dy: DS.Border.hairline))
            NSColor(DS.Material.playerCursorFill).setFill()
            ring.fill()
            NSColor(DS.Material.playerCursorRing).setStroke()
            ring.lineWidth = DS.Border.hairline
            ring.stroke()
            let arm = side / 4
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: rect.midX - arm, y: rect.midY))
            plus.line(to: NSPoint(x: rect.midX + arm, y: rect.midY))
            plus.move(to: NSPoint(x: rect.midX, y: rect.midY - arm))
            plus.line(to: NSPoint(x: rect.midX, y: rect.midY + arm))
            plus.lineWidth = DS.Border.bar - DS.Border.hairline / 2
            NSColor(DS.Color.ink).setStroke()
            plus.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }()
}

extension View {
    /// The plus pointer while the pointer is on this view.
    func plusCursor() -> some View {
        onHover { inside in
            if inside { PlayerCursor.plus.push() } else { NSCursor.pop() }
        }
    }
}
