import AppKit
import AVFoundation
import SwiftUI

/// A meeting recorded with video, on its transcript (docs/mockups/meeting-video.html, 22; Figma
/// 3.26): the video in a column left of the lines, and its size and how much room it takes.
///
/// Since 3 Dec 2026 its controls are the player on linear.app (`PlayerControls`), on the
/// picture itself, shown while the pointer is on it or it isn't playing; the pointer there is a
/// plus and a click anywhere plays or pauses. The video is the only Play a filmed meeting has.
///
/// It plays through `MeetingPlayer`, the same clock as the filled line, so a click on the
/// picture or on a line moves the one recording. Before it plays it shows a still from the film.
struct MeetingVideoColumn: View {
    let meeting: Meeting
    let video: URL

    @State private var player = MeetingPlayer.shared
    @State private var poster: NSImage?
    @State private var pixels: CGSize?
    @State private var bytes: Int64?
    @State private var isHovering = false

    private var isLoaded: Bool { player.playing == video }
    private var isPlaying: Bool { isLoaded && !player.isPaused }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.snug) {
            picture
                .overlay(alignment: .bottom) {
                    if isHovering || !isPlaying {
                        PlayerControls(url: video, duration: meeting.duration, onPicture: true)
                            .padding(.horizontal, DS.Material.playerInset)
                            .padding(.bottom, DS.Space.base)
                    }
                }
                .onHover { isHovering = $0 }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(DS.Color.border, lineWidth: DS.Border.hairline))
            HStack(spacing: DS.Space.wide) {
                if let pixels { fact("Video", "\(Int(pixels.width)) × \(Int(pixels.height))") }
                if let bytes { fact("Size", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
            }
        }
        .padding(DS.Space.snug)
        .frame(width: DS.Material.videoColumn, alignment: .topLeading)
        .task(id: video) { await load() }
    }

    private var picture: some View {
        ZStack {
            DS.Color.videoBacking
            if isLoaded, let playing = player.video {
                VideoSurface(player: playing)
            } else if let poster {
                Image(nsImage: poster).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .plusCursor()
    }

    private var aspect: CGFloat {
        guard let pixels, pixels.height > 0 else { return DS.Material.videoPoster.width / DS.Material.videoPoster.height }
        return pixels.width / pixels.height
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(spacing: DS.Space.snug) {
            Text(label).foregroundStyle(DS.Color.dim)
            Text(value).foregroundStyle(DS.Color.inkSecondary)
        }
        .font(DS.Font.caption)
    }

    private func toggle() {
        if isPlaying { player.pause() } else { player.play(video) }
    }

    /// The film's size, its room on disk, and a still from a second in (the first frame can
    /// come a moment after the sound starts).
    private func load() async {
        bytes = (try? video.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let asset = AVURLAsset(url: video)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize) {
            pixels = size
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = DS.Material.videoPoster
        generator.appliesPreferredTrackTransform = true
        let at = CMTime(seconds: min(1, meeting.duration / 2), preferredTimescale: 600)
        if let still = try? await generator.image(at: at).image {
            poster = NSImage(cgImage: still, size: .zero)
        }
    }
}

/// The video's picture: AppKit's player layer, which SwiftUI has no view for.
private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        VideoScreens.shared.show(layer)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer else { return }
        layer.player = player
        VideoScreens.shared.show(layer)
    }
}
